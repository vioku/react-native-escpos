import Foundation
import NitroModules

// MARK: - Shared Nitro ArrayBuffer Conversion Helpers

enum TransportBytes {
  /// Copies a JS-backed `ArrayBuffer` into an owned Swift `Data` synchronously.
  /// Must be called on the JS thread before crossing into `Promise.async`.
  static func copyBytes(from buffer: ArrayBuffer) -> Data {
    guard buffer.size > 0 else { return Data() }
    return Data(bytes: buffer.data, count: buffer.size)
  }

  /// Allocates a Nitro `ArrayBuffer` copying `data`, safely handling empty `Data()`
  /// (where `withUnsafeBytes` yields a nil `baseAddress`).
  static func makeArrayBuffer(from data: Data) -> ArrayBuffer {
    guard !data.isEmpty else {
      return ArrayBuffer.allocate(size: 0)
    }
    let buffer = ArrayBuffer.allocate(size: data.count)
    data.withUnsafeBytes { raw in
      if let base = raw.baseAddress {
        memcpy(buffer.data, base, data.count)
      }
    }
    return buffer
  }
}

// MARK: - Shared Numeric Validation

enum TransportValidation {
  /// Validates a finite non-negative integer, clamping huge finite values in the Double domain
  /// before converting to `Int` to prevent Swift integer overflow traps.
  static func parseNonNegativeInt(
    _ value: Double,
    max maxValue: Int,
    fieldName: String,
    makeError: (String) -> Error
  ) throws -> Int {
    guard value.isFinite, value >= 0, value.rounded(.towardZero) == value else {
      throw makeError("\(fieldName) must be a non-negative integer (received \(value))")
    }
    return Int(min(value, Double(maxValue)))
  }
}

// MARK: - Shared Queue-Confined Two-Way Read + Coalesce Session

/// Queue-confined FIFO read session shared by `TcpConnection` and `BleDataSession`.
///
/// Guarantees:
/// - Bounds both idle buffered bytes (`maxBufferBytes`, optional `maxBufferPackets`) and
///   bytes accumulated during an active coalescing window (`maxBufferBytes`) so a misbehaving
///   peer cannot cause unbounded memory growth.
/// - Coalesces rapid multi-packet responses (`coalesceMs` sliding step up to `maxCoalesceTotalMs`).
/// - Returns empty `Data()` on timeout with 0 bytes (Android parity).
/// - Uses `DispatchSourceTimer` (`TcpTimer`) so cancelled timers release closures immediately.
final class ReadCoalesceSession: @unchecked Sendable {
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

  private let queue: DispatchQueue
  private let defaultTimeoutMs: Int
  private let coalesceMs: Int
  private let maxCoalesceTotalMs: Int
  private let maxBufferBytes: Int
  private let maxBufferPackets: Int?
  private let makeDisconnectedError: () -> Error

  // Strictly confined to `self.queue`.
  private var isActive = false
  private var bufferedChunks: [Data] = []
  private var bufferedByteCount = 0
  private var activeRead: PendingRead?
  private var queuedReads: [PendingRead] = []

  init(
    queue: DispatchQueue,
    defaultTimeoutMs: Int = 1_000,
    coalesceMs: Int = 20,
    maxCoalesceTotalMs: Int = 500,
    maxBufferBytes: Int = 64 * 1024,
    maxBufferPackets: Int? = nil,
    makeDisconnectedError: @escaping () -> Error
  ) {
    self.queue = queue
    self.defaultTimeoutMs = defaultTimeoutMs
    self.coalesceMs = coalesceMs
    self.maxCoalesceTotalMs = maxCoalesceTotalMs
    self.maxBufferBytes = max(1, maxBufferBytes)
    self.maxBufferPackets = maxBufferPackets
    self.makeDisconnectedError = makeDisconnectedError
  }

  // MARK: - Lifecycle (Must be called on `queue`)

  func activateOnQueue() {
    isActive = true
    bufferedChunks.removeAll(keepingCapacity: false)
    bufferedByteCount = 0
  }

  func resetBufferOnQueue() {
    bufferedChunks.removeAll(keepingCapacity: false)
    bufferedByteCount = 0
  }

  /// Deactivates the session.
  /// - Parameters:
  ///   - error: Error used to fail any waiting reads with 0 collected bytes.
  ///   - clearBuffer: Pass `false` for TCP EOF so buffered bytes received right before FIN
  ///     remain readable by one subsequent `read()`; pass `true` for BLE teardown.
  func deactivateOnQueue(error: Error, clearBuffer: Bool) {
    isActive = false

    if let current = activeRead, !current.finished {
      if !current.collected.isEmpty {
        finishActiveReadOnQueue(.success(current.collected))
      } else {
        finishActiveReadOnQueue(.failure(error))
      }
    }

    let pending = queuedReads
    queuedReads.removeAll()
    for req in pending where !req.finished {
      req.finished = true
      req.continuation.resume(throwing: error)
    }

    if clearBuffer {
      bufferedChunks.removeAll(keepingCapacity: false)
      bufferedByteCount = 0
    }
  }

  // MARK: - Incoming Data & Read API

  func handleIncomingBytesOnQueue(_ bytes: Data) {
    guard !bytes.isEmpty else { return }

    if let current = activeRead, !current.finished {
      let remainingBudget = maxBufferBytes - current.collected.count
      if bytes.count <= remainingBudget {
        current.collected.append(bytes)
        if current.collected.count >= maxBufferBytes {
          // Cap reached: deliver immediately so memory stays strictly bounded.
          finishActiveReadOnQueue(.success(current.collected))
          pumpNextReadOnQueue()
        } else {
          scheduleCoalesceOnQueue(for: current)
        }
      } else {
        if remainingBudget > 0 {
          current.collected.append(bytes.prefix(remainingBudget))
        }
        let overflowTail = Data(bytes.dropFirst(max(0, remainingBudget)))
        finishActiveReadOnQueue(.success(current.collected))
        if !overflowTail.isEmpty {
          appendToBufferOnQueue(overflowTail)
        }
        pumpNextReadOnQueue()
      }
      return
    }

    appendToBufferOnQueue(bytes)
  }

  func read(timeoutMs: Int) async throws -> Data {
    let waitMs = timeoutMs > 0 ? timeoutMs : defaultTimeoutMs
    return try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Data, Error>) in
      queue.async { [self] in
        let request = PendingRead(waitMs: waitMs, continuation: continuation)
        queuedReads.append(request)
        if activeRead == nil {
          pumpNextReadOnQueue()
        }
      }
    }
  }

  // MARK: - Internal Buffer & Coalesce Engine (Confined to `queue`)

  private func appendToBufferOnQueue(_ bytes: Data) {
    if bytes.count >= maxBufferBytes {
      bufferedChunks = [Data(bytes.suffix(maxBufferBytes))]
      bufferedByteCount = bufferedChunks[0].count
      return
    }

    bufferedChunks.append(bytes)
    bufferedByteCount += bytes.count

    while bufferedByteCount > maxBufferBytes
      || (maxBufferPackets != nil && bufferedChunks.count > maxBufferPackets!)
    {
      if bufferedByteCount > maxBufferBytes, bufferedChunks.count == 1 {
        let trimmed = Data(bufferedChunks[0].suffix(maxBufferBytes))
        bufferedChunks[0] = trimmed
        bufferedByteCount = trimmed.count
        break
      }
      let dropped = bufferedChunks.removeFirst()
      bufferedByteCount -= dropped.count
    }
  }

  private func drainBufferInto(_ target: inout Data) {
    while !bufferedChunks.isEmpty && target.count < maxBufferBytes {
      let head = bufferedChunks[0]
      let remaining = maxBufferBytes - target.count
      if head.count <= remaining {
        target.append(head)
        bufferedChunks.removeFirst()
        bufferedByteCount -= head.count
      } else {
        target.append(head.prefix(remaining))
        bufferedChunks[0] = Data(head.dropFirst(remaining))
        bufferedByteCount -= remaining
      }
    }
  }

  private func pumpNextReadOnQueue() {
    guard activeRead == nil, !queuedReads.isEmpty else { return }
    let request = queuedReads.removeFirst()

    if !bufferedChunks.isEmpty {
      drainBufferInto(&request.collected)

      if !isActive || request.collected.count >= maxBufferBytes {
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
      request.continuation.resume(throwing: makeDisconnectedError())
      pumpNextReadOnQueue()
      return
    }

    activeRead = request
    request.waitTimer = TcpTimer.makeOneShot(on: queue, delayMs: request.waitMs) {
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
    let totalCoalesceMs = max(coalesceMs, min(request.waitMs, maxCoalesceTotalMs))
    let deadline: DispatchTime
    if let existing = request.coalesceDeadline {
      deadline = existing
    } else {
      deadline = now + .milliseconds(totalCoalesceMs)
      request.coalesceDeadline = deadline
    }

    let remainingNs =
      deadline.uptimeNanoseconds > now.uptimeNanoseconds
      ? deadline.uptimeNanoseconds - now.uptimeNanoseconds
      : 0
    if remainingNs == 0 {
      finishActiveReadOnQueue(.success(request.collected))
      pumpNextReadOnQueue()
      return
    }

    let stepMs = max(1, min(coalesceMs, Int((remainingNs + 999_999) / 1_000_000)))
    request.coalesceTimer = TcpTimer.makeOneShot(on: queue, delayMs: stepMs) {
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
