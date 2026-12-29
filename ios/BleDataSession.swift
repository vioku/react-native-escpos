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

  private final class PendingRead {
    let waitMs: Int
    let continuation: CheckedContinuation<Data, Error>
    var collected = Data()
    var waitTimer: DispatchSourceTimer?
    var coalesceTimer: DispatchSourceTimer?
    var coalesceDeadline: DispatchTime?
    var finished = false

    init(waitMs: Int, continuation: CheckedContinuation<Data, Error>) {
      self.waitMs = waitMs
      self.continuation = continuation
    }
  }

  let queue: DispatchQueue
  private let chunkTimeoutMs: Int
  private let onStalledDisconnect: () -> Void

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

  private var readQueue: [Data] = []
  private var readQueueByteCount = 0
  private var activeRead: PendingRead?
  private var queuedReads: [PendingRead] = []

  init(
    queue: DispatchQueue,
    chunkTimeoutMs: Int = BleConstants.writeChunkTimeoutMs,
    onStalledDisconnect: @escaping () -> Void
  ) {
    self.queue = queue
    self.chunkTimeoutMs = chunkTimeoutMs
    self.onStalledDisconnect = onStalledDisconnect
  }

  // MARK: - Session Activation & Teardown (Must be called on `queue`)

  func activateOnQueue(transport: any BleSessionTransport) {
    self.transport = transport
    self.isActive = true
    self.readQueue.removeAll(keepingCapacity: false)
    self.readQueueByteCount = 0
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

    if let currentRead = activeRead, !currentRead.finished {
      if !currentRead.collected.isEmpty {
        finishActiveReadOnQueue(.success(currentRead.collected))
      } else {
        finishActiveReadOnQueue(.failure(error))
      }
    }
    let pendingReads = queuedReads
    queuedReads.removeAll()
    for req in pendingReads {
      if !req.finished {
        req.finished = true
        req.continuation.resume(throwing: error)
      }
    }

    readQueue.removeAll(keepingCapacity: false)
    readQueueByteCount = 0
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

  // MARK: - Two-Way Read With 20 ms Multi-Notification Coalescing

  func handleIncomingNotificationOnQueue(_ bytes: Data) {
    guard isActive, !bytes.isEmpty else { return }

    if let currentRead = activeRead, !currentRead.finished {
      currentRead.collected.append(bytes)
      scheduleCoalesceOnQueue(for: currentRead)
      return
    }

    readQueue.append(bytes)
    readQueueByteCount += bytes.count
    while readQueue.count > BleConstants.maxReadQueuePackets
      || readQueueByteCount > BleConstants.maxReadBufferBytes
    {
      let dropped = readQueue.removeFirst()
      readQueueByteCount -= dropped.count
    }
  }

  func read(timeoutMs: Int) async throws -> Data {
    let waitMs = timeoutMs > 0 ? timeoutMs : BleConstants.defaultReadTimeoutMs
    return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
      queue.async { [self] in
        let request = PendingRead(waitMs: waitMs, continuation: continuation)
        queuedReads.append(request)
        if activeRead == nil {
          pumpNextReadOnQueue()
        }
      }
    }
  }

  private func pumpNextReadOnQueue() {
    guard activeRead == nil, !queuedReads.isEmpty else { return }
    let request = queuedReads.removeFirst()

    if !readQueue.isEmpty {
      for pkt in readQueue {
        request.collected.append(pkt)
      }
      readQueue.removeAll(keepingCapacity: true)
      readQueueByteCount = 0

      if !isActive {
        request.finished = true
        request.continuation.resume(returning: request.collected)
        pumpNextReadOnQueue()
        return
      }
      activeRead = request
      scheduleCoalesceOnQueue(for: request)
      return
    }

    guard isActive else {
      request.finished = true
      request.continuation.resume(throwing: BleError.disconnected("BLE printer is not connected"))
      pumpNextReadOnQueue()
      return
    }

    activeRead = request
    request.waitTimer = BleTimer.makeOneShot(on: queue, delayMs: request.waitMs) {
      [weak self, weak request] in
      guard let self, let request, self.activeRead === request, !request.finished else { return }
      // Timeout with 0 bytes returns empty Data (Android parity).
      self.finishActiveReadOnQueue(.success(request.collected))
      self.pumpNextReadOnQueue()
    }
  }

  private func scheduleCoalesceOnQueue(for request: PendingRead) {
    request.waitTimer?.cancel()
    request.waitTimer = nil
    request.coalesceTimer?.cancel()
    request.coalesceTimer = nil

    let now = DispatchTime.now()
    let totalCoalesceMs = max(
      BleConstants.readCoalesceMs,
      min(request.waitMs, BleConstants.maxReadCoalesceTotalMs)
    )
    let deadline: DispatchTime
    if let existing = request.coalesceDeadline {
      deadline = existing
    } else {
      deadline = now + .milliseconds(totalCoalesceMs)
      request.coalesceDeadline = deadline
    }

    let remainingNs = deadline.uptimeNanoseconds > now.uptimeNanoseconds
      ? deadline.uptimeNanoseconds - now.uptimeNanoseconds
      : 0
    if remainingNs == 0 {
      finishActiveReadOnQueue(.success(request.collected))
      pumpNextReadOnQueue()
      return
    }

    let stepMs = max(1, min(BleConstants.readCoalesceMs, Int((remainingNs + 999_999) / 1_000_000)))
    request.coalesceTimer = BleTimer.makeOneShot(on: queue, delayMs: stepMs) {
      [weak self, weak request] in
      guard let self, let request, self.activeRead === request, !request.finished else { return }
      self.finishActiveReadOnQueue(.success(request.collected))
      self.pumpNextReadOnQueue()
    }
  }

  private func finishActiveReadOnQueue(_ result: Result<Data, Error>) {
    guard let current = activeRead, !current.finished else { return }
    current.finished = true
    current.waitTimer?.cancel()
    current.waitTimer = nil
    current.coalesceTimer?.cancel()
    current.coalesceTimer = nil
    activeRead = nil
    current.continuation.resume(with: result)
  }
}
