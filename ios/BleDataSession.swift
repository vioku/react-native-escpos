import Foundation

// MARK: - Internal Transport Seam (Enables Deterministic Backpressure & Read Unit Tests)

protocol BleSessionTransport: AnyObject {
  var canSendWriteWithoutResponse: Bool { get }
  var maxWritePayloadLength: Int { get }
  var prefersWriteWithoutResponse: Bool { get }
  func writeChunk(_ data: Data, withoutResponse: Bool)
  func cancelTransport()
}

/// Queue-confined BLE data session handling:
/// - Serialized FIFO write queue with CoreBluetooth `.withoutResponse` backpressure
///   (`canSendWriteWithoutResponse` + `peripheralIsReady`) and `.withResponse` ACK wait
/// - Bounded 5 s per-chunk watchdog (`DispatchSourceTimer`) with fail-fast disconnect on stall
/// - Configurable inter-chunk `delayMs` pacing for budget thermal printers with small RAM buffers
/// - Two-way `read(timeoutMs)` with 20 ms multi-notification coalescing (500 ms total cap)
///   backed by a bounded 256-packet / 64 KB buffer
final class BleDataSession: @unchecked Sendable {
  private struct PendingWrite {
    let data: Data
    let config: BleWriteConfig
    let continuation: CheckedContinuation<Int, Error>
  }

  let queue: DispatchQueue
  private let chunkTimeoutMs: Int
  private let onStalledDisconnect: () -> Void
  private let readSession: ReadCoalesceSession

  // All mutable properties below are strictly confined to `self.queue`.
  private weak var transport: (any BleSessionTransport)?
  private var isActive = false

  private var activeWrite: PendingWrite?
  private var activeWriteOffset = 0
  private var activeWritePendingChunk: Data?
  private var waitingForReady = false
  private var waitingForResponse = false
  private var writeTimeoutTimer: DispatchSourceTimer?
  private var writeDelayTimer: DispatchSourceTimer?
  private var queuedWrites: [PendingWrite] = []

  init(
    queue: DispatchQueue,
    chunkTimeoutMs: Int = BleConstants.writeChunkTimeoutMs,
    onStalledDisconnect: @escaping () -> Void
  ) {
    self.queue = queue
    self.chunkTimeoutMs = chunkTimeoutMs
    self.onStalledDisconnect = onStalledDisconnect
    self.readSession = ReadCoalesceSession(
      queue: queue,
      defaultTimeoutMs: BleConstants.defaultReadTimeoutMs,
      coalesceMs: BleConstants.readCoalesceMs,
      maxCoalesceTotalMs: BleConstants.maxReadCoalesceTotalMs,
      maxBufferBytes: BleConstants.maxReadBufferBytes,
      maxBufferPackets: BleConstants.maxReadQueuePackets
    ) {
      BleError.disconnected("BLE printer is not connected")
    }
  }

  // MARK: - Session Activation & Teardown (Must be called on `queue`)

  func activateOnQueue(transport: any BleSessionTransport) {
    self.transport = transport
    self.isActive = true
    self.readSession.activateOnQueue()
  }

  func deactivateOnQueue(error: BleError) {
    isActive = false
    transport = nil

    writeTimeoutTimer?.cancel()
    writeTimeoutTimer = nil
    writeDelayTimer?.cancel()
    writeDelayTimer = nil
    waitingForReady = false
    waitingForResponse = false
    activeWritePendingChunk = nil
    activeWriteOffset = 0

    if let current = activeWrite {
      activeWrite = nil
      current.continuation.resume(throwing: error)
    }
    let pendingWrites = queuedWrites
    queuedWrites.removeAll()
    for item in pendingWrites {
      item.continuation.resume(throwing: error)
    }

    readSession.deactivateOnQueue(error: error, clearBuffer: true)
  }

  // MARK: - Serialized Write With Backpressure

  func write(data: Data, config: BleWriteConfig) async throws -> Int {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
      queue.async { [self] in
        guard isActive, transport != nil else {
          continuation.resume(
            throwing: BleError.disconnected("BLE printer is not connected")
          )
          return
        }
        if data.isEmpty {
          continuation.resume(returning: 0)
          return
        }
        queuedWrites.append(PendingWrite(data: data, config: config, continuation: continuation))
        if activeWrite == nil {
          pumpNextWriteOnQueue()
        }
      }
    }
  }

  func handleIsReadyToSendWriteWithoutResponseOnQueue() {
    guard isActive, waitingForReady, let current = activeWrite, let chunk = activeWritePendingChunk,
          let activeTransport = transport
    else {
      return
    }
    guard activeTransport.canSendWriteWithoutResponse else { return }

    waitingForReady = false
    writeTimeoutTimer?.cancel()
    writeTimeoutTimer = nil
    activeWritePendingChunk = nil

    activeTransport.writeChunk(chunk, withoutResponse: true)
    advanceAfterChunkSentOnQueue(current: current, sentCount: chunk.count)
  }

  func handleDidWriteValueOnQueue(error: Error?) {
    guard waitingForResponse else { return }
    waitingForResponse = false
    writeTimeoutTimer?.cancel()
    writeTimeoutTimer = nil

    guard let current = activeWrite else { return }
    if let error {
      finishActiveWriteOnQueue(
        .failure(BleError.writeFailed("BLE write failed: \(error.localizedDescription)"))
      )
      pumpNextWriteOnQueue()
      return
    }

    let sentCount = activeWritePendingChunk?.count ?? 0
    activeWritePendingChunk = nil
    advanceAfterChunkSentOnQueue(current: current, sentCount: sentCount)
  }

  private func pumpNextWriteOnQueue() {
    guard activeWrite == nil, !queuedWrites.isEmpty else { return }
    let next = queuedWrites.removeFirst()
    guard isActive, transport != nil else {
      next.continuation.resume(throwing: BleError.disconnected("BLE printer is not connected"))
      let rest = queuedWrites
      queuedWrites.removeAll()
      for item in rest {
        item.continuation.resume(throwing: BleError.disconnected("BLE printer is not connected"))
      }
      return
    }

    activeWrite = next
    activeWriteOffset = 0
    sendNextChunkOnQueue(current: next)
  }

  private func sendNextChunkOnQueue(current: PendingWrite) {
    guard isActive, let activeTransport = transport else {
      finishActiveWriteOnQueue(.failure(BleError.disconnected("BLE printer is not connected")))
      return
    }

    let total = current.data.count
    if activeWriteOffset >= total {
      finishActiveWriteOnQueue(.success(total))
      pumpNextWriteOnQueue()
      return
    }

    let maxPayload = max(BleConstants.minBlePayload, activeTransport.maxWritePayloadLength)
    let requested = current.config.chunkSize > 0 ? current.config.chunkSize : maxPayload
    let effectiveChunk = min(requested, maxPayload)
    let end = min(activeWriteOffset + effectiveChunk, total)
    let chunk = current.data.subdata(in: activeWriteOffset..<end)

    if activeTransport.prefersWriteWithoutResponse {
      if activeTransport.canSendWriteWithoutResponse {
        activeTransport.writeChunk(chunk, withoutResponse: true)
        advanceAfterChunkSentOnQueue(current: current, sentCount: chunk.count)
      } else {
        // CoreBluetooth backpressure: suspend until `peripheralIsReady(toSendWriteWithoutResponse:)`.
        waitingForReady = true
        activeWritePendingChunk = chunk
        armWriteWatchdogOnQueue(message: "Timed out waiting for BLE write readiness (backpressure)")
      }
    } else {
      waitingForResponse = true
      activeWritePendingChunk = chunk
      armWriteWatchdogOnQueue(message: "Timed out waiting for BLE write confirmation")
      activeTransport.writeChunk(chunk, withoutResponse: false)
    }
  }

  private func advanceAfterChunkSentOnQueue(current: PendingWrite, sentCount: Int) {
    activeWriteOffset += sentCount
    let total = current.data.count
    if activeWriteOffset >= total {
      finishActiveWriteOnQueue(.success(total))
      pumpNextWriteOnQueue()
      return
    }

    if current.config.delayMs > 0 {
      writeDelayTimer?.cancel()
      writeDelayTimer = BleTimer.makeOneShot(on: queue, delayMs: current.config.delayMs) {
        [weak self] in
        guard let self, self.isActive, let stillActive = self.activeWrite else { return }
        self.writeDelayTimer?.cancel()
        self.writeDelayTimer = nil
        self.sendNextChunkOnQueue(current: stillActive)
      }
    } else {
      // Yield back to the serial queue so incoming delegate callbacks / disconnect events interleave cleanly.
      queue.async { [weak self] in
        guard let self, self.isActive, let stillActive = self.activeWrite else { return }
        self.sendNextChunkOnQueue(current: stillActive)
      }
    }
  }

  private func armWriteWatchdogOnQueue(message: String) {
    writeTimeoutTimer?.cancel()
    writeTimeoutTimer = BleTimer.makeOneShot(on: queue, delayMs: chunkTimeoutMs) { [weak self] in
      guard let self else { return }
      self.writeTimeoutTimer?.cancel()
      self.writeTimeoutTimer = nil
      self.waitingForReady = false
      self.waitingForResponse = false
      self.activeWritePendingChunk = nil

      let err = BleError.writeFailed(message)
      self.finishActiveWriteOnQueue(.failure(err))
      // Fail-fast: close stalled BLE link so late callbacks cannot collide with future writes.
      self.onStalledDisconnect()
    }
  }

  private func finishActiveWriteOnQueue(_ result: Result<Int, Error>) {
    writeTimeoutTimer?.cancel()
    writeTimeoutTimer = nil
    writeDelayTimer?.cancel()
    writeDelayTimer = nil
    waitingForReady = false
    waitingForResponse = false
    activeWritePendingChunk = nil
    activeWriteOffset = 0
    guard let current = activeWrite else { return }
    activeWrite = nil
    current.continuation.resume(with: result)
  }

  // MARK: - Two-Way Read With 20 ms Multi-Notification Coalescing (Bounded 64 KB)

  func handleIncomingNotificationOnQueue(_ bytes: Data) {
    guard isActive, !bytes.isEmpty else { return }
    readSession.handleIncomingBytesOnQueue(bytes)
  }

  func read(timeoutMs: Int) async throws -> Data {
    try await readSession.read(timeoutMs: timeoutMs)
  }
}
