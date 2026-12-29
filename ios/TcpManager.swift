import Foundation
import NitroModules
#if canImport(UIKit)
import UIKit
#endif

/// Nitro `HybridTcpManagerSpec` implementation for iOS using Apple's `Network.framework`.
///
/// Mirrors Android's `TcpManager.kt` architecture and public contract:
/// - Multi-printer concurrent connection pool keyed by canonical `id` (`host:port` / `[ipv6]:port`)
/// - Per-ID async connect serialization and instance-identity disconnect cleanup
/// - Synchronous `ArrayBuffer` & option extraction before crossing into `Promise.async`
/// - Native ephemeral one-shot `send()` and reachability `ping()`
/// - Dual Bonjour mDNS + bounded `/24` subnet `TcpScanner`
final class TcpManager: HybridTcpManagerSpec, @unchecked Sendable {
  private let lock = TcpUnfairLock()
  private let connectGate = TcpPerKeyAsyncGate()
  private let callbackQueue = DispatchQueue(
    label: "com.vioku.escpos.tcp.manager.events",
    qos: .userInitiated
  )

  private var isShutdown = false
  private var connections: [String: TcpConnection] = [:]
  private var discoveredMetadata: [String: (name: String, source: String)] = [:]

  private let deviceFoundListeners = TcpListenerRegistry<(NativeTcpDevice) -> Void>()
  private let scanFinishedListeners = TcpListenerRegistry<() -> Void>()
  private let scanFailedListeners = TcpListenerRegistry<(Double, String) -> Void>()
  private let connectedListeners = TcpListenerRegistry<(NativeTcpDevice) -> Void>()
  private let disconnectedListeners = TcpListenerRegistry<(String, String, Double) -> Void>()
  private let connectionFailedListeners =
    TcpListenerRegistry<(String, String, Double, String) -> Void>()

  private var scanner: TcpScanner!
  private var terminateObserver: NSObjectProtocol?

  override init() {
    super.init()

    self.scanner = TcpScanner(
      callbackQueue: callbackQueue,
      isConnected: { [weak self] id in
        self?.isConnectionActive(id: id) ?? false
      },
      onDeviceFound: { [weak self] snapshot in
        self?.handleDiscoveredDevice(snapshot)
      },
      onScanFinished: { [weak self] in
        guard let self else { return }
        for listener in self.scanFinishedListeners.snapshot() {
          listener()
        }
      },
      onScanFailed: { [weak self] code, reason in
        guard let self else { return }
        let numericCode = Double(code)
        for listener in self.scanFailedListeners.snapshot() {
          listener(numericCode, reason)
        }
      }
    )

    #if canImport(UIKit)
    self.terminateObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.willTerminateNotification,
      object: nil,
      queue: nil
    ) { [weak self] _ in
      self?.cleanup()
    }
    #endif
  }

  deinit {
    if let observer = terminateObserver {
      NotificationCenter.default.removeObserver(observer)
    }
    cleanup()
  }

  func dispose() {
    cleanup()
  }

  // MARK: - Lifecycle & Cleanup

  private func cleanup() {
    let snapshot: [TcpConnection] = lock.withLock {
      if isShutdown { return [] }
      isShutdown = true
      let list = Array(connections.values)
      connections.removeAll()
      discoveredMetadata.removeAll()
      return list
    }

    scanner?.shutdown()
    for conn in snapshot {
      conn.shutdown()
    }
    deviceFoundListeners.removeAll()
    scanFinishedListeners.removeAll()
    scanFailedListeners.removeAll()
    connectedListeners.removeAll()
    disconnectedListeners.removeAll()
    connectionFailedListeners.removeAll()
  }

  private func checkNotShutdown() throws {
    let shutdown = lock.withLock { isShutdown }
    if shutdown {
      throw TcpError.disconnected("TcpManager is shut down")
    }
  }

  private func isConnectionActive(id: String) -> Bool {
    lock.withLock { connections[id]?.isConnected() == true }
  }

  private func handleDiscoveredDevice(_ snapshot: TcpDeviceSnapshot) {
    lock.withLock {
      if !snapshot.name.isEmpty || discoveredMetadata[snapshot.id] == nil {
        discoveredMetadata[snapshot.id] = (snapshot.name, snapshot.source)
      }
    }
    let nativeDevice = snapshot.toNative()
    for listener in deviceFoundListeners.snapshot() {
      listener(nativeDevice)
    }
  }

  // MARK: - Connection Management

  func connect(
    host: String,
    options: NativeTcpConnectOptions
  ) throws -> Promise<NativeTcpDevice> {
    // Extract Sendable primitives synchronously before crossing async boundary.
    let rawPort = options.port
    let rawTimeoutMs = options.timeoutMs
    let keepAlive = options.keepAlive
    let noDelay = options.noDelay

    return Promise.async { [self] in
      do {
        try checkNotShutdown()
        let address = try TcpAddress.parse(host: host, rawPort: rawPort)
        let config = try TcpConnectConfig(
          port: rawPort,
          timeoutMs: rawTimeoutMs,
          keepAlive: keepAlive,
          noDelay: noDelay
        )

        await connectGate.acquire(address.id)
        defer { connectGate.release(address.id) }

        try checkNotShutdown()

        // Replace any existing connection for the same host:port and wait until its socket
        // is cancelled before opening the replacement (critical for single-client LAN printers).
        let previous: TcpConnection? = lock.withLock {
          connections.removeValue(forKey: address.id)
        }
        if let previous {
          await previous.disconnectAndWait()
        }

        let meta = lock.withLock { discoveredMetadata[address.id] }
        let conn = TcpConnection(
          address: address,
          name: meta?.name ?? "",
          source: meta?.source ?? "direct",
          callbackQueue: callbackQueue
        ) { [weak self] closedConn in
          self?.handleConnectionDisconnected(closedConn)
        }

        do {
          try await conn.connect(config: config)
          let shutdownDuringConnect = lock.withLock { () -> Bool in
            if isShutdown { return true }
            connections[address.id] = conn
            return false
          }
          if shutdownDuringConnect {
            conn.shutdown()
            throw TcpError.disconnected("TcpManager is shut down")
          }

          let device = conn.snapshot(connected: true).toNative()
          for listener in connectedListeners.snapshot() {
            listener(device)
          }
          return device
        } catch {
          conn.shutdown()
          let reason = (error as? TcpError)?.errorDescription ?? error.localizedDescription
          let portDouble = Double(address.port)
          for listener in connectionFailedListeners.snapshot() {
            listener(address.id, address.host, portDouble, reason)
          }
          throw error
        }
      } catch let error as TcpError {
        throw error.toRuntimeError()
      } catch {
        throw RuntimeError.error(
          withMessage: "[ESCPOS_ERR:CONNECTION_FAILED] \(error.localizedDescription)"
        )
      }
    }
  }

  private func handleConnectionDisconnected(_ closedConn: TcpConnection) {
    // Instance-identity check prevents an old connection callback from removing a newer one.
    lock.withLock {
      if connections[closedConn.id] === closedConn {
        connections.removeValue(forKey: closedConn.id)
      }
    }
    let portDouble = Double(closedConn.port)
    for listener in disconnectedListeners.snapshot() {
      listener(closedConn.id, closedConn.host, portDouble)
    }
  }

  func disconnect(connectionId: String) throws -> Promise<Void> {
    let normalizedId = connectionId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return Promise.async { [self] in
      if normalizedId.isEmpty {
        let snapshot: [TcpConnection] = lock.withLock {
          let list = Array(connections.values)
          connections.removeAll()
          return list
        }
        for conn in snapshot {
          await conn.disconnectAndWait()
        }
      } else {
        let target: TcpConnection? = lock.withLock {
          connections.removeValue(forKey: normalizedId)
        }
        if let target {
          await target.disconnectAndWait()
        }
      }
    }
  }

  func getConnectedDevices() throws -> Promise<[NativeTcpDevice]> {
    return Promise.async { [self] in
      let snapshot: [TcpConnection] = lock.withLock {
        Array(connections.values)
      }
      return snapshot
        .filter { $0.isConnected() }
        .map { $0.snapshot(connected: true).toNative() }
    }
  }

  func ping(host: String, options: NativeTcpConnectOptions) throws -> Promise<Bool> {
    let rawPort = options.port
    let rawTimeoutMs = options.timeoutMs
    let keepAlive = options.keepAlive
    let noDelay = options.noDelay

    return Promise.async {
      do {
        let address = try TcpAddress.parse(host: host, rawPort: rawPort)
        let config = try TcpConnectConfig(
          port: rawPort,
          timeoutMs: rawTimeoutMs,
          keepAlive: keepAlive,
          noDelay: noDelay
        )
        return try await TcpEphemeralOps.probe(address: address, config: config)
      } catch let error as TcpError {
        throw error.toRuntimeError()
      } catch {
        throw RuntimeError.error(
          withMessage: "[ESCPOS_ERR:INTERNAL_ERROR] \(error.localizedDescription)"
        )
      }
    }
  }

  // MARK: - Data I/O

  func write(
    connectionId: String,
    data: ArrayBuffer,
    options: NativeWriteOptions
  ) throws -> Promise<Double> {
    // Copy JS-backed ArrayBuffer synchronously on the JS thread before dispatching async.
    let payload = Self.copyBytes(from: data)
    let rawChunkSize = options.chunkSize
    let rawDelayMs = options.delayMs
    let id = connectionId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    return Promise.async { [self] in
      do {
        guard !id.isEmpty else {
          throw TcpError.invalidArgument("TCP connectionId must not be empty")
        }
        let config = try TcpWriteConfig(chunkSize: rawChunkSize, delayMs: rawDelayMs)
        guard let conn = lock.withLock({ connections[id] }) else {
          throw TcpError.disconnected("TCP printer \(id) is not connected")
        }
        let written = try await conn.write(data: payload, config: config)
        return Double(written)
      } catch let error as TcpError {
        throw error.toRuntimeError()
      } catch {
        throw RuntimeError.error(
          withMessage: "[ESCPOS_ERR:WRITE_FAILED] \(error.localizedDescription)"
        )
      }
    }
  }

  func send(
    host: String,
    data: ArrayBuffer,
    connectOptions: NativeTcpConnectOptions,
    writeOptions: NativeWriteOptions
  ) throws -> Promise<Double> {
    // Copy JS-backed ArrayBuffer and C++ option fields synchronously before async dispatch.
    let payload = Self.copyBytes(from: data)
    let rawPort = connectOptions.port
    let rawTimeoutMs = connectOptions.timeoutMs
    let keepAlive = connectOptions.keepAlive
    let noDelay = connectOptions.noDelay
    let rawChunkSize = writeOptions.chunkSize
    let rawDelayMs = writeOptions.delayMs

    return Promise.async { [self] in
      do {
        try checkNotShutdown()
        let address = try TcpAddress.parse(host: host, rawPort: rawPort)
        let connectConfig = try TcpConnectConfig(
          port: rawPort,
          timeoutMs: rawTimeoutMs,
          keepAlive: keepAlive,
          noDelay: noDelay
        )
        let writeConfig = try TcpWriteConfig(chunkSize: rawChunkSize, delayMs: rawDelayMs)
        let written = try await TcpEphemeralOps.sendOneShot(
          address: address,
          data: payload,
          connectConfig: connectConfig,
          writeConfig: writeConfig
        )
        return Double(written)
      } catch let error as TcpError {
        throw error.toRuntimeError()
      } catch {
        throw RuntimeError.error(
          withMessage: "[ESCPOS_ERR:WRITE_FAILED] \(error.localizedDescription)"
        )
      }
    }
  }

  func read(connectionId: String, timeoutMs: Double) throws -> Promise<ArrayBuffer> {
    let id = connectionId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let rawTimeoutMs = timeoutMs

    return Promise.async { [self] in
      do {
        guard !id.isEmpty else {
          throw TcpError.invalidArgument("TCP connectionId must not be empty")
        }
        let parsedTimeout = try TcpValidation.parseNonNegativeInt(
          rawTimeoutMs,
          max: TcpConstants.maxReadTimeoutMs,
          fieldName: "timeoutMs"
        )
        guard let conn = lock.withLock({ connections[id] }) else {
          throw TcpError.disconnected("TCP printer \(id) is not connected")
        }
        let bytes = try await conn.read(timeoutMs: parsedTimeout)
        return Self.makeArrayBuffer(from: bytes)
      } catch let error as TcpError {
        throw error.toRuntimeError()
      } catch {
        throw RuntimeError.error(
          withMessage: "[ESCPOS_ERR:DISCONNECTED] \(error.localizedDescription)"
        )
      }
    }
  }

  // MARK: - Discovery

  func startScan(options: NativeTcpScanOptions) throws -> Promise<Void> {
    let rawPorts = options.ports
    let rawTimeoutMs = options.timeoutMs
    let rawProbeTimeoutMs = options.probeTimeoutMs
    let useMdns = options.useMdns
    let useSubnetScan = options.useSubnetScan
    let subnetPrefix = options.subnetPrefix

    return Promise.async { [self] in
      do {
        try checkNotShutdown()
        let config = try TcpScanConfig(
          rawPorts: rawPorts,
          timeoutMs: rawTimeoutMs,
          probeTimeoutMs: rawProbeTimeoutMs,
          useMdns: useMdns,
          useSubnetScan: useSubnetScan,
          subnetPrefix: subnetPrefix
        )
        lock.withLock {
          discoveredMetadata.removeAll()
        }
        try await scanner.start(config: config)
      } catch let error as TcpError {
        throw error.toRuntimeError()
      } catch {
        throw RuntimeError.error(
          withMessage: "[ESCPOS_ERR:INTERNAL_ERROR] \(error.localizedDescription)"
        )
      }
    }
  }

  func stopScan() throws -> Promise<Void> {
    return Promise.async { [self] in
      await scanner.stop()
    }
  }

  // MARK: - Event Listeners

  func onDeviceFound(
    callback: @escaping (_ device: NativeTcpDevice) -> Void
  ) throws -> () -> Void {
    deviceFoundListeners.add(callback)
  }

  func onScanFinished(callback: @escaping () -> Void) throws -> () -> Void {
    scanFinishedListeners.add(callback)
  }

  func onScanFailed(
    callback: @escaping (_ code: Double, _ reason: String) -> Void
  ) throws -> () -> Void {
    scanFailedListeners.add(callback)
  }

  func onConnected(
    callback: @escaping (_ device: NativeTcpDevice) -> Void
  ) throws -> () -> Void {
    connectedListeners.add(callback)
  }

  func onDisconnected(
    callback: @escaping (_ id: String, _ host: String, _ port: Double) -> Void
  ) throws -> () -> Void {
    disconnectedListeners.add(callback)
  }

  func onConnectionFailed(
    callback: @escaping (_ id: String, _ host: String, _ port: Double, _ reason: String) -> Void
  ) throws -> () -> Void {
    connectionFailedListeners.add(callback)
  }

  // MARK: - ArrayBuffer Conversion Helpers

  private static func copyBytes(from buffer: ArrayBuffer) -> Data {
    guard buffer.size > 0 else { return Data() }
    return Data(bytes: buffer.data, count: buffer.size)
  }

  private static func makeArrayBuffer(from data: Data) -> ArrayBuffer {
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
