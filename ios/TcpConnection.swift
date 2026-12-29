import Foundation
import Network

/// Thread-safe single-printer raw TCP/IP connection backed by Apple's `Network.framework`.
///
/// Key guarantees:
/// - All socket state transitions, passive receives, reads, and writes are serialized on a
///   dedicated serial `DispatchQueue` so writes to the same printer never interleave while
///   multiple `TcpConnection` instances print to different printers in parallel.
/// - Fail-fast handling of `NWPath.UnsatisfiedReason.localNetworkDenied` and definitive POSIX
///   errors (`ECONNREFUSED`, `EHOSTUNREACH`, `ENETUNREACH`) with strict connect deadline timers.
/// - Continuous single passive receive loop into a bounded 64 KB buffer so peer disconnects emit
///   `onDisconnected` immediately and `read()` timeouts never leave dangling receive callbacks.
/// - Two-way `read()` with 20 ms multi-packet coalescing (capped at 500 ms) matching Android.
/// - Non-hanging `disconnect()` and `shutdown()` that immediately fail in-flight I/O.
final class TcpConnection: @unchecked Sendable {
  let address: TcpAddress
  let name: String
  let source: String

  var id: String { address.id }
  var host: String { address.host }
  var port: Int { address.port }

  private enum LifecycleState {
    case idle
    case connecting
    case connected
    case closed
  }

  private struct PendingWrite {
    let data: Data
    let config: TcpWriteConfig
    let continuation: CheckedContinuation<Int, Error>
  }

  private final class PendingRead {
    let waitMs: Int
    let continuation: CheckedContinuation<Data, Error>
    var collected = Data()
    var waitTimer: DispatchWorkItem?
    var coalesceTimer: DispatchWorkItem?
    var coalesceDeadline: DispatchTime?
    var finished = false

    init(waitMs: Int, continuation: CheckedContinuation<Data, Error>) {
      self.waitMs = waitMs
      self.continuation = continuation
    }
  }

  private let queue: DispatchQueue
  private let callbackQueue: DispatchQueue
  private let stateLock = TcpUnfairLock()
  private let onDisconnectedHandler: @Sendable (TcpConnection) -> Void

  // Synchronized via `stateLock` for lock-free/non-blocking `isConnected()` checks.
  private var connectedFlag = false

  // All properties below are strictly confined to `self.queue`.
  private var state: LifecycleState = .idle
  private var nwConnection: NWConnection?
  private var connectContinuation: CheckedContinuation<Void, Error>?
  private var connectTimeoutWork: DispatchWorkItem?
  private var disconnectedNotified = false
  private var eofReached = false

  private var receiveBuffer = Data()
  private var activeRead: PendingRead?
  private var queuedReads: [PendingRead] = []

  private var activeWrite: PendingWrite?
  private var writeDelayWork: DispatchWorkItem?
  private var queuedWrites: [PendingWrite] = []

  init(
    address: TcpAddress,
    name: String = "",
    source: String = "direct",
    callbackQueue: DispatchQueue = DispatchQueue(
      label: "com.vioku.escpos.tcp.events",
      qos: .userInitiated
    ),
    onDisconnected: @escaping @Sendable (TcpConnection) -> Void
  ) {
    self.address = address
    self.name = name
    self.source = source
    self.queue = DispatchQueue(label: "com.vioku.escpos.tcp.\(address.id)", qos: .userInitiated)
    self.callbackQueue = callbackQueue
    self.onDisconnectedHandler = onDisconnected
  }

  func isConnected() -> Bool {
    stateLock.withLock { connectedFlag }
  }

  func snapshot(connected: Bool? = nil) -> TcpDeviceSnapshot {
    TcpDeviceSnapshot(
      id: address.id,
      host: address.host,
      port: address.port,
      name: name,
      source: source,
      connected: connected ?? isConnected()
    )
  }

  // MARK: - Connect

  func connect(config: TcpConnectConfig) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      queue.async { [self] in
        guard state != .closed else {
          continuation.resume(
            throwing: TcpError.disconnected("TCP connection \(address.id) is shut down")
          )
          return
        }

        closeOnQueue(notify: false, reasonError: nil, keepOpenForReconnect: true)

        let parameters = Self.makeParameters(keepAlive: config.keepAlive, noDelay: config.noDelay)
        let conn = NWConnection(host: address.nwHost, port: address.nwPort, using: parameters)

        state = .connecting
        nwConnection = conn
        connectContinuation = continuation
        eofReached = false
        disconnectedNotified = false
        receiveBuffer.removeAll(keepingCapacity: false)

        let timeoutWork = DispatchWorkItem { [weak self, weak conn] in
          guard let self, let conn, self.nwConnection === conn, self.state == .connecting else {
            return
          }
          let error: TcpError
          if TcpNetworkHelpers.isLocalNetworkDenied(error: nil, path: conn.currentPath) {
            error = .permissionDenied(
              TcpNetworkHelpers.localNetworkDeniedMessage(action: "connecting to \(self.address.id)")
            )
          } else {
            error = .connectionTimeout(
              "Timed out connecting to \(self.address.id) after \(config.timeoutMs)ms"
            )
          }
          self.failConnectOnQueue(error)
        }
        connectTimeoutWork = timeoutWork
        queue.asyncAfter(deadline: .now() + .milliseconds(config.timeoutMs), execute: timeoutWork)

        conn.stateUpdateHandler = { [weak self, weak conn] newState in
          guard let self, let conn, self.nwConnection === conn else { return }
          self.handleConnectionStateOnQueue(newState, connection: conn)
        }

        conn.start(queue: queue)
      }
    }
  }

  private func handleConnectionStateOnQueue(
    _ newState: NWConnection.State,
    connection conn: NWConnection
  ) {
    switch newState {
    case .ready:
      guard state == .connecting else { return }
      connectTimeoutWork?.cancel()
      connectTimeoutWork = nil
      state = .connected
      setConnectedFlag(true)

      let cont = connectContinuation
      connectContinuation = nil
      startReceiveLoopOnQueue(connection: conn)
      cont?.resume(returning: ())

    case .waiting(let nwError):
      guard state == .connecting else { return }
      if TcpNetworkHelpers.isDefinitiveConnectFailure(error: nwError, path: conn.currentPath) {
        let mapped = TcpNetworkHelpers.mapConnectError(
          nwError,
          path: conn.currentPath,
          target: address.id
        )
        failConnectOnQueue(mapped)
      }

    case .failed(let nwError):
      if state == .connecting {
        let mapped = TcpNetworkHelpers.mapConnectError(
          nwError,
          path: conn.currentPath,
          target: address.id
        )
        failConnectOnQueue(mapped)
      } else if state == .connected {
        let disconnectErr = TcpError.disconnected(
          "TCP connection \(address.id) failed: \(nwError.localizedDescription)"
        )
        closeOnQueue(notify: true, reasonError: disconnectErr)
      }

    case .cancelled:
      if state == .connecting {
        failConnectOnQueue(.disconnected("TCP connection \(address.id) was cancelled"))
      }

    case .setup, .preparing:
      break

    @unknown default:
      break
    }
  }

  private func failConnectOnQueue(_ error: TcpError) {
    connectTimeoutWork?.cancel()
    connectTimeoutWork = nil
    let conn = nwConnection
    nwConnection = nil
    state = .closed
    setConnectedFlag(false)
    conn?.stateUpdateHandler = nil
    conn?.cancel()

    let cont = connectContinuation
    connectContinuation = nil
    cont?.resume(throwing: error)
  }

  // MARK: - Passive Receive Loop

  private func startReceiveLoopOnQueue(connection conn: NWConnection) {
    conn.receive(
      minimumIncompleteLength: 1,
      maximumLength: TcpConstants.receiveChunkLength
    ) { [weak self, weak conn] data, _, isComplete, error in
      guard let self, let conn, self.nwConnection === conn else { return }

      if let data, !data.isEmpty {
        self.handleIncomingBytesOnQueue(data)
      }

      if let error {
        self.eofReached = true
        let err = TcpError.disconnected(
          "Failed to read from \(self.address.id): \(error.localizedDescription)"
        )
        self.closeOnQueue(notify: true, reasonError: err)
        return
      }

      if isComplete {
        self.eofReached = true
        let err = TcpError.disconnected("TCP printer \(self.address.id) closed the connection")
        self.closeOnQueue(notify: true, reasonError: err)
        return
      }

      if self.state == .connected {
        self.startReceiveLoopOnQueue(connection: conn)
      }
    }
  }

  private func handleIncomingBytesOnQueue(_ chunk: Data) {
    if let currentRead = activeRead, !currentRead.finished {
      currentRead.collected.append(chunk)
      scheduleCoalesceOnQueue(for: currentRead)
      return
    }

    receiveBuffer.append(chunk)
    if receiveBuffer.count > TcpConstants.maxReceiveBufferBytes {
      let overflow = receiveBuffer.count - TcpConstants.maxReceiveBufferBytes
      receiveBuffer.removeFirst(overflow)
    }
  }

  // MARK: - Serialized Write

  func write(data: Data, config: TcpWriteConfig) async throws -> Int {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
      queue.async { [self] in
        guard state == .connected, nwConnection != nil else {
          continuation.resume(
            throwing: TcpError.disconnected("TCP printer \(address.id) is not connected")
          )
          return
        }

        if data.isEmpty {
          continuation.resume(returning: 0)
          return
        }

        let request = PendingWrite(data: data, config: config, continuation: continuation)
        queuedWrites.append(request)
        if activeWrite == nil {
          pumpNextWriteOnQueue()
        }
      }
    }
  }

  private func pumpNextWriteOnQueue() {
    guard activeWrite == nil, !queuedWrites.isEmpty else { return }
    let next = queuedWrites.removeFirst()

    guard state == .connected, let conn = nwConnection else {
      next.continuation.resume(
        throwing: TcpError.disconnected("TCP printer \(address.id) is not connected")
      )
      failAllQueuedWritesOnQueue(
        TcpError.disconnected("TCP printer \(address.id) is not connected")
      )
      return
    }

    activeWrite = next
    sendChunkOnQueue(connection: conn, request: next, offset: 0)
  }

  private func sendChunkOnQueue(
    connection conn: NWConnection,
    request: PendingWrite,
    offset: Int
  ) {
    guard state == .connected, nwConnection === conn else {
      finishActiveWriteOnQueue(
        .failure(TcpError.disconnected("TCP printer \(address.id) is not connected"))
      )
      return
    }

    let total = request.data.count
    let chunkSize = request.config.chunkSize
    let end: Int
    if chunkSize <= 0 || chunkSize >= total {
      end = total
    } else {
      end = min(offset + chunkSize, total)
    }

    let slice = request.data.subdata(in: offset..<end)
    conn.send(
      content: slice,
      contentContext: .defaultMessage,
      isComplete: true,
      completion: .contentProcessed { [weak self, weak conn] error in
        guard let self, let conn else { return }
        if self.nwConnection !== conn || self.activeWrite == nil {
          return
        }

        if let error {
          let writeErr = TcpError.writeFailed(
            "Failed to write to \(self.address.id): \(error.localizedDescription)"
          )
          self.finishActiveWriteOnQueue(.failure(writeErr))
          self.closeOnQueue(notify: true, reasonError: writeErr)
          return
        }

        if end >= total {
          self.finishActiveWriteOnQueue(.success(total))
          self.pumpNextWriteOnQueue()
          return
        }

        if request.config.delayMs > 0 {
          let delayWork = DispatchWorkItem { [weak self, weak conn] in
            guard let self, let conn, self.nwConnection === conn else { return }
            self.writeDelayWork = nil
            self.sendChunkOnQueue(connection: conn, request: request, offset: end)
          }
          self.writeDelayWork = delayWork
          self.queue.asyncAfter(
            deadline: .now() + .milliseconds(request.config.delayMs),
            execute: delayWork
          )
        } else {
          self.sendChunkOnQueue(connection: conn, request: request, offset: end)
        }
      }
    )
  }

  private func finishActiveWriteOnQueue(_ result: Result<Int, Error>) {
    writeDelayWork?.cancel()
    writeDelayWork = nil
    guard let current = activeWrite else { return }
    activeWrite = nil
    current.continuation.resume(with: result)
  }

  private func failAllQueuedWritesOnQueue(_ error: Error) {
    let pending = queuedWrites
    queuedWrites.removeAll()
    for item in pending {
      item.continuation.resume(throwing: error)
    }
  }

  // MARK: - Two-Way Read with Multi-Packet Coalescing

  func read(timeoutMs: Int) async throws -> Data {
    let waitMs = timeoutMs > 0 ? timeoutMs : TcpConstants.defaultReadTimeoutMs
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

    if !receiveBuffer.isEmpty {
      request.collected = receiveBuffer
      receiveBuffer.removeAll(keepingCapacity: true)
      if eofReached || state != .connected {
        request.finished = true
        request.continuation.resume(returning: request.collected)
        pumpNextReadOnQueue()
        return
      }
      activeRead = request
      scheduleCoalesceOnQueue(for: request)
      return
    }

    guard state == .connected, !eofReached else {
      request.finished = true
      request.continuation.resume(
        throwing: TcpError.disconnected("TCP printer \(address.id) is not connected")
      )
      pumpNextReadOnQueue()
      return
    }

    activeRead = request
    let waitWork = DispatchWorkItem { [weak self, weak request] in
      guard let self, let request, self.activeRead === request, !request.finished else { return }
      // Timeout with 0 bytes returns empty Data (Android parity).
      self.finishActiveReadOnQueue(.success(request.collected))
      self.pumpNextReadOnQueue()
    }
    request.waitTimer = waitWork
    queue.asyncAfter(deadline: .now() + .milliseconds(request.waitMs), execute: waitWork)
  }

  private func scheduleCoalesceOnQueue(for request: PendingRead) {
    request.waitTimer?.cancel()
    request.waitTimer = nil
    request.coalesceTimer?.cancel()

    let now = DispatchTime.now()
    let totalCoalesceMs = max(
      TcpConstants.readCoalesceMs,
      min(request.waitMs, TcpConstants.maxReadCoalesceTotalMs)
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

    let stepNs = min(UInt64(TcpConstants.readCoalesceMs) * 1_000_000, remainingNs)
    let coalesceWork = DispatchWorkItem { [weak self, weak request] in
      guard let self, let request, self.activeRead === request, !request.finished else { return }
      self.finishActiveReadOnQueue(.success(request.collected))
      self.pumpNextReadOnQueue()
    }
    request.coalesceTimer = coalesceWork
    queue.asyncAfter(deadline: now + .nanoseconds(Int(stepNs)), execute: coalesceWork)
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

  // MARK: - Disconnect & Shutdown

  /// Immediately closes the connection, fails any in-flight operations, and emits
  /// `onDisconnected` at most once if the connection had been established.
  func disconnect() {
    queue.async { [self] in
      closeOnQueue(
        notify: true,
        reasonError: TcpError.disconnected("TCP printer \(address.id) disconnected")
      )
    }
  }

  /// Closes the connection and suspends until `nwConnection.cancel()` has executed on `self.queue`,
  /// matching Android's synchronous `socket.close()` guarantee so an immediate follow-up `Tcp.send()`
  /// or `Tcp.connect()` to a single-client hardware printer never races with the closing socket.
  func disconnectAndWait() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      queue.async { [self] in
        closeOnQueue(
          notify: true,
          reasonError: TcpError.disconnected("TCP printer \(address.id) disconnected")
        )
        continuation.resume()
      }
    }
  }

  /// Silent teardown safe to invoke during app termination or `deinit` (emits no events).
  func shutdown() {
    queue.async { [self] in
      closeOnQueue(
        notify: false,
        reasonError: TcpError.disconnected("TCP connection \(address.id) is shut down")
      )
    }
  }

  private func closeOnQueue(
    notify: Bool,
    reasonError: Error?,
    keepOpenForReconnect: Bool = false
  ) {
    let wasConnected = (state == .connected)
    let err = reasonError ?? TcpError.disconnected("TCP printer \(address.id) is not connected")

    connectTimeoutWork?.cancel()
    connectTimeoutWork = nil
    if let cont = connectContinuation {
      connectContinuation = nil
      cont.resume(throwing: err)
    }

    let conn = nwConnection
    nwConnection = nil
    state = keepOpenForReconnect ? .idle : .closed
    setConnectedFlag(false)

    conn?.stateUpdateHandler = nil
    conn?.cancel()

    finishActiveWriteOnQueue(.failure(err))
    failAllQueuedWritesOnQueue(err)

    if let currentRead = activeRead, !currentRead.finished {
      if !currentRead.collected.isEmpty {
        finishActiveReadOnQueue(.success(currentRead.collected))
      } else {
        finishActiveReadOnQueue(.failure(err))
      }
    }
    let pendingReads = queuedReads
    queuedReads.removeAll()
    for readReq in pendingReads {
      if !readReq.finished {
        readReq.finished = true
        readReq.continuation.resume(throwing: err)
      }
    }

    if notify && wasConnected && !disconnectedNotified {
      disconnectedNotified = true
      let handler = onDisconnectedHandler
      callbackQueue.async { [self] in
        handler(self)
      }
    }
  }

  private func setConnectedFlag(_ value: Bool) {
    stateLock.withLock { connectedFlag = value }
  }

  // MARK: - Shared NWParameters

  static func makeParameters(keepAlive: Bool, noDelay: Bool) -> NWParameters {
    let tcpOptions = NWProtocolTCP.Options()
    tcpOptions.noDelay = noDelay
    tcpOptions.enableKeepalive = keepAlive
    if keepAlive {
      tcpOptions.keepaliveIdle = 30
      tcpOptions.keepaliveInterval = 10
      tcpOptions.keepaliveCount = 3
    }
    return NWParameters(tls: nil, tcp: tcpOptions)
  }
}
