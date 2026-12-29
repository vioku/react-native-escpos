import Foundation
import Network

/// Queue-confined ephemeral TCP operations (`Tcp.ping` and one-shot `Tcp.send`).
///
/// Both operations use `DispatchSourceTimer` with `[weak self]` plus an explicit `selfRetain`
/// cleared inside `finish(_:)`, so cancelling long watchdog timers (up to 600 s) releases the
/// operation and its raster payload `Data` from memory immediately upon completion.
enum TcpEphemeralOps {
  /// Ephemeral TCP reachability probe (`Tcp.ping`).
  /// Returns `true` if connectable, `false` on unreachable/refused/timeout,
  /// and throws `TcpError.permissionDenied` when Local Network access is denied.
  static func probe(address: TcpAddress, config: TcpConnectConfig) async throws -> Bool {
    try await withCheckedThrowingContinuation { continuation in
      let op = ProbeOperation(address: address, config: config, continuation: continuation)
      op.start()
    }
  }

  /// Ephemeral one-shot print job (`Tcp.send`) outside the persistent connection pool.
  /// Sends a graceful TCP FIN (`contentContext: .finalMessage, isComplete: true`) on the
  /// final chunk and guards the write phase with an Android-parity scaled watchdog timer.
  static func sendOneShot(
    address: TcpAddress,
    data: Data,
    connectConfig: TcpConnectConfig,
    writeConfig: TcpWriteConfig
  ) async throws -> Int {
    try await withCheckedThrowingContinuation { continuation in
      let op = OneShotSendOperation(
        address: address,
        data: data,
        connectConfig: connectConfig,
        writeConfig: writeConfig,
        continuation: continuation
      )
      op.start()
    }
  }
}

// MARK: - ProbeOperation

private final class ProbeOperation: @unchecked Sendable {
  private let address: TcpAddress
  private let config: TcpConnectConfig
  private let queue: DispatchQueue
  private let connection: NWConnection
  private var continuation: CheckedContinuation<Bool, Error>?
  private var timeoutTimer: DispatchSourceTimer?
  private var selfRetain: ProbeOperation?
  private var completed = false

  init(
    address: TcpAddress,
    config: TcpConnectConfig,
    continuation: CheckedContinuation<Bool, Error>
  ) {
    self.address = address
    self.config = config
    self.queue = DispatchQueue(label: "com.vioku.escpos.tcp.ping.\(address.id)")
    let parameters = TcpConnection.makeParameters(
      keepAlive: config.keepAlive,
      noDelay: config.noDelay
    )
    self.connection = NWConnection(host: address.nwHost, port: address.nwPort, using: parameters)
    self.continuation = continuation
  }

  func start() {
    selfRetain = self

    timeoutTimer = TcpTimer.makeOneShot(on: queue, delayMs: config.timeoutMs) { [weak self] in
      guard let self else { return }
      if TcpNetworkHelpers.isLocalNetworkDenied(error: nil, path: self.connection.currentPath) {
        self.finish(.failure(
          TcpError.permissionDenied(
            TcpNetworkHelpers.localNetworkDeniedMessage(action: "pinging \(self.address.id)")
          )
        ))
      } else {
        self.finish(.success(false))
      }
    }

    connection.stateUpdateHandler = { [weak self] state in
      guard let self else { return }
      switch state {
      case .ready:
        self.finish(.success(true))
      case .waiting(let err):
        if TcpNetworkHelpers.isLocalNetworkDenied(error: err, path: self.connection.currentPath) {
          self.finish(.failure(
            TcpError.permissionDenied(
              TcpNetworkHelpers.localNetworkDeniedMessage(action: "pinging \(self.address.id)")
            )
          ))
        } else if TcpNetworkHelpers.isDefinitiveConnectFailure(
          error: err,
          path: self.connection.currentPath
        ) {
          self.finish(.success(false))
        }
      case .failed(let err):
        if TcpNetworkHelpers.isLocalNetworkDenied(error: err, path: self.connection.currentPath) {
          self.finish(.failure(
            TcpError.permissionDenied(
              TcpNetworkHelpers.localNetworkDeniedMessage(action: "pinging \(self.address.id)")
            )
          ))
        } else {
          self.finish(.success(false))
        }
      case .cancelled:
        self.finish(.success(false))
      default:
        break
      }
    }

    connection.start(queue: queue)
  }

  private func finish(_ result: Result<Bool, Error>) {
    guard !completed else { return }
    completed = true
    timeoutTimer?.cancel()
    timeoutTimer = nil
    connection.stateUpdateHandler = nil
    connection.cancel()
    let cont = continuation
    continuation = nil
    selfRetain = nil
    cont?.resume(with: result)
  }
}

// MARK: - OneShotSendOperation

private final class OneShotSendOperation: @unchecked Sendable {
  private let address: TcpAddress
  private var payload: Data?
  private let connectConfig: TcpConnectConfig
  private let writeConfig: TcpWriteConfig
  private let queue: DispatchQueue
  private let connection: NWConnection
  private var continuation: CheckedContinuation<Int, Error>?
  private var activeTimer: DispatchSourceTimer?
  private var delayTimer: DispatchSourceTimer?
  private var selfRetain: OneShotSendOperation?
  private var completed = false
  private var connected = false

  init(
    address: TcpAddress,
    data: Data,
    connectConfig: TcpConnectConfig,
    writeConfig: TcpWriteConfig,
    continuation: CheckedContinuation<Int, Error>
  ) {
    self.address = address
    self.payload = data
    self.connectConfig = connectConfig
    self.writeConfig = writeConfig
    self.queue = DispatchQueue(label: "com.vioku.escpos.tcp.send.\(address.id)")
    let parameters = TcpConnection.makeParameters(
      keepAlive: connectConfig.keepAlive,
      noDelay: connectConfig.noDelay
    )
    self.connection = NWConnection(host: address.nwHost, port: address.nwPort, using: parameters)
    self.continuation = continuation
  }

  func start() {
    selfRetain = self

    activeTimer = TcpTimer.makeOneShot(on: queue, delayMs: connectConfig.timeoutMs) { [weak self] in
      guard let self else { return }
      if TcpNetworkHelpers.isLocalNetworkDenied(error: nil, path: self.connection.currentPath) {
        self.finish(.failure(
          TcpError.permissionDenied(
            TcpNetworkHelpers.localNetworkDeniedMessage(action: "sending to \(self.address.id)")
          )
        ))
      } else {
        self.finish(.failure(
          TcpError.connectionTimeout(
            "Timed out connecting to \(self.address.id) after \(self.connectConfig.timeoutMs)ms"
          )
        ))
      }
    }

    connection.stateUpdateHandler = { [weak self] state in
      guard let self, !self.completed else { return }
      switch state {
      case .ready:
        guard !self.connected else { return }
        self.connected = true
        self.startWritePhase()

      case .waiting(let err):
        guard !self.connected else { return }
        if TcpNetworkHelpers.isDefinitiveConnectFailure(
          error: err,
          path: self.connection.currentPath
        ) {
          self.finish(.failure(
            TcpNetworkHelpers.mapConnectError(
              err,
              path: self.connection.currentPath,
              target: self.address.id
            )
          ))
        }

      case .failed(let err):
        if self.connected {
          self.finish(.failure(
            TcpError.writeFailed(
              "Failed to write TCP print job to \(self.address.id): \(err.localizedDescription)"
            )
          ))
        } else {
          self.finish(.failure(
            TcpNetworkHelpers.mapConnectError(
              err,
              path: self.connection.currentPath,
              target: self.address.id
            )
          ))
        }

      case .cancelled:
        if !self.completed {
          self.finish(.failure(TcpError.writeFailed("TCP send to \(self.address.id) was cancelled")))
        }

      default:
        break
      }
    }

    connection.start(queue: queue)
  }

  private func startWritePhase() {
    activeTimer?.cancel()
    activeTimer = nil

    let data = payload ?? Data()
    let watchdogMs = TcpValidation.computeSendWatchdogMs(
      payloadSize: data.count,
      connectTimeoutMs: connectConfig.timeoutMs,
      chunkSize: writeConfig.chunkSize,
      delayMs: writeConfig.delayMs
    )
    activeTimer = TcpTimer.makeOneShot(on: queue, delayMs: watchdogMs) { [weak self] in
      guard let self else { return }
      self.finish(.failure(
        TcpError.writeFailed(
          "Timed out writing TCP print job to \(self.address.id) after \(watchdogMs)ms"
        )
      ))
    }

    if data.isEmpty {
      connection.send(
        content: Data(),
        contentContext: .finalMessage,
        isComplete: true,
        completion: .contentProcessed { [weak self] error in
          guard let self else { return }
          if let error {
            self.finish(.failure(
              TcpError.writeFailed(
                "Failed to write TCP print job to \(self.address.id): \(error.localizedDescription)"
              )
            ))
          } else {
            self.finish(.success(0))
          }
        }
      )
      return
    }

    sendNextChunk(offset: 0)
  }

  private func sendNextChunk(offset: Int) {
    guard !completed, let data = payload else { return }
    let total = data.count
    let end =
      if writeConfig.chunkSize <= 0 || writeConfig.chunkSize >= total {
        total
      } else {
        min(offset + writeConfig.chunkSize, total)
      }
    let isLast = (end >= total)
    let slice = data.subdata(in: offset..<end)

    connection.send(
      content: slice,
      contentContext: isLast ? .finalMessage : .defaultMessage,
      isComplete: true,
      completion: .contentProcessed { [weak self] error in
        guard let self, !self.completed else { return }
        if let error {
          self.finish(.failure(
            TcpError.writeFailed(
              "Failed to write TCP print job to \(self.address.id): \(error.localizedDescription)"
            )
          ))
          return
        }

        if isLast {
          self.finish(.success(total))
          return
        }

        if self.writeConfig.delayMs > 0 {
          self.delayTimer?.cancel()
          self.delayTimer = TcpTimer.makeOneShot(
            on: self.queue,
            delayMs: self.writeConfig.delayMs
          ) { [weak self] in
            guard let self else { return }
            self.delayTimer?.cancel()
            self.delayTimer = nil
            self.sendNextChunk(offset: end)
          }
        } else {
          self.sendNextChunk(offset: end)
        }
      }
    )
  }

  private func finish(_ result: Result<Int, Error>) {
    guard !completed else { return }
    completed = true
    activeTimer?.cancel()
    activeTimer = nil
    delayTimer?.cancel()
    delayTimer = nil
    payload = nil
    connection.stateUpdateHandler = nil
    connection.cancel()
    let cont = continuation
    continuation = nil
    selfRetain = nil
    cont?.resume(with: result)
  }
}
