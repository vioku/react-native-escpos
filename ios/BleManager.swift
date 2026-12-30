@preconcurrency import CoreBluetooth
import Foundation
import NitroModules
#if canImport(UIKit)
import UIKit
#endif

/// Nitro `HybridBleManagerSpec` implementation for iOS using Apple's `CoreBluetooth`.
///
/// Key engineering guarantees:
/// - Lazy `CBCentralManager` initialization: never triggers the iOS Bluetooth permission prompt
///   at app startup; `hasPermissions()` reads static `CBManager.authorization` directly.
/// - Pre-flight `NSBluetoothAlwaysUsageDescription` check prevents hard TCC privacy crashes.
/// - Reconnect without re-scanning via `retrievePeripherals(withIdentifiers:)`.
/// - Synchronous `ArrayBuffer` & option extraction before crossing into `Promise.async`.
/// - Clean radio-off teardown and full `dispose()` / `deinit` / `willTerminate` cleanup.
final class BleManager: HybridBleManagerSpec, @unchecked Sendable {
  private let queue = DispatchQueue(label: "com.vioku.escpos.ble.io", qos: .userInitiated)
  private let callbackQueue = DispatchQueue(
    label: "com.vioku.escpos.ble.events",
    qos: .userInitiated
  )
  private let lock = BleLock()
  private let connectGate = BleAsyncGate()
  private let connectAbort = BleConnectAbortController()

  // Event listener registries.
  private let deviceFoundListeners = BleListenerRegistry<(NativeBleDevice) -> Void>()
  private let scanFinishedListeners = BleListenerRegistry<() -> Void>()
  private let scanFailedListeners = BleListenerRegistry<(Double, String) -> Void>()
  private let connectedListeners = BleListenerRegistry<(NativeBleDevice) -> Void>()
  private let disconnectedListeners = BleListenerRegistry<(String) -> Void>()
  private let connectionFailedListeners = BleListenerRegistry<(String, String) -> Void>()
  private let stateChangedListeners = BleListenerRegistry<(Bool) -> Void>()

  private var connection: BleConnection!
  private var centralBridge: CentralDelegateBridge!
  private var terminateObserver: NSObjectProtocol?

  // Lock-protected flags for synchronous `isSupported()` / shutdown checks.
  private var isShutdown = false
  private var knownUnsupported = false

  // Child store holding all `self.queue`-confined CoreBluetooth central state so `deinit`
  // can schedule asynchronous teardown on `centralState` without resurrecting `BleManager`.
  private let centralState = BleCentralState()

  override init() {
    super.init()

    self.connection = BleConnection(
      queue: queue,
      callbackQueue: callbackQueue
    ) { [weak self] address in
      guard let self else { return }
      for listener in self.disconnectedListeners.snapshot() {
        listener(address)
      }
    }
    self.centralBridge = CentralDelegateBridge(owner: self)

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

  // MARK: - Lifecycle & Teardown

  private func cleanup() {
    let shouldCleanup = lock.withLock { () -> Bool in
      if isShutdown { return false }
      isShutdown = true
      return true
    }
    guard shouldCleanup else { return }

    connectAbort.signalDisconnect()
    centralState.shutdown(on: queue)
    connection.shutdown()

    deviceFoundListeners.removeAll()
    scanFinishedListeners.removeAll()
    scanFailedListeners.removeAll()
    connectedListeners.removeAll()
    disconnectedListeners.removeAll()
    connectionFailedListeners.removeAll()
    stateChangedListeners.removeAll()
  }

  private func checkNotShutdown() throws {
    if lock.withLock({ isShutdown }) {
      throw BleError.disconnected("BleManager is shut down")
    }
  }

  // MARK: - Support, State & Permissions

  func isSupported() throws -> Bool {
    #if targetEnvironment(simulator)
    return false
    #else
    return !lock.withLock { knownUnsupported }
    #endif
  }

  func isEnabled() throws -> Promise<Bool> {
    #if targetEnvironment(simulator)
    return Promise.async { false }
    #else
    return Promise.async { [self] in
      guard !lock.withLock({ isShutdown }) else { return false }
      guard BlePermissionHelpers.hasBluetoothUsageDescription() else { return false }

      // Avoid triggering the iOS permission prompt during passive `isEnabled()` checks.
      let auth = CBManager.authorization
      guard auth == .allowedAlways else { return false }

      let (_, state) = await ensureCentralState(allowPrompt: false)
      return state == .poweredOn
    }
    #endif
  }

  func hasPermissions() throws -> Bool {
    #if targetEnvironment(simulator)
    return false
    #else
    guard BlePermissionHelpers.hasBluetoothUsageDescription() else {
      return false
    }
    return CBManager.authorization == .allowedAlways
    #endif
  }

  func requestPermissions() throws -> Promise<Bool> {
    #if targetEnvironment(simulator)
    return Promise.async { false }
    #else
    return Promise.async { [self] in
      do {
        try checkNotShutdown()
        guard BlePermissionHelpers.hasBluetoothUsageDescription() else {
          throw BlePermissionHelpers.missingUsageDescriptionError()
        }

        switch CBManager.authorization {
        case .allowedAlways:
          return true
        case .denied, .restricted:
          return false
        case .notDetermined:
          // Lazily creating CBCentralManager triggers the system Bluetooth permission dialog.
          _ = await ensureCentralState(allowPrompt: true)
          return CBManager.authorization == .allowedAlways
        @unknown default:
          return false
        }
      } catch let error as BleError {
        throw error.toRuntimeError()
      } catch {
        throw RuntimeError.error(
          withMessage: "[ESCPOS_ERR:PERMISSION_DENIED] \(error.localizedDescription)"
        )
      }
    }
    #endif
  }

  // MARK: - Scanning

  func startScan(options: NativeBleScanOptions) throws -> Promise<Void> {
    let rawTimeoutMs = options.timeoutMs
    let rawServiceUuids = options.serviceUuids

    return Promise.async { [self] in
      do {
        try checkNotShutdown()
        let config = try BleScanConfig(timeoutMs: rawTimeoutMs, rawServiceUuids: rawServiceUuids)
        let central = try await requirePoweredOnCentral()

        try await withCheckedThrowingContinuation {
          (continuation: CheckedContinuation<Void, Error>) in
          queue.async { [self] in
            guard !lock.withLock({ isShutdown }) else {
              continuation.resume(throwing: BleError.disconnected("BleManager is shut down"))
              return
            }
            guard central.state == .poweredOn else {
              continuation.resume(throwing: BleError.bluetoothDisabled("Bluetooth is disabled"))
              return
            }

            stopScanOnQueue(notify: false)

            // Prune stale discovered peripherals from previous scans to keep memory bounded
            // in long-running POS sessions, preserving only any currently connected peripheral.
            let connectedId = connection.currentDeviceSnapshot().flatMap { UUID(uuidString: $0.address) }
            if let connectedId {
              centralState.discoveredPeripherals = centralState.discoveredPeripherals.filter { $0.key == connectedId }
              centralState.discoveredMeta = centralState.discoveredMeta.filter { $0.key == connectedId }
            } else {
              centralState.discoveredPeripherals.removeAll(keepingCapacity: false)
              centralState.discoveredMeta.removeAll(keepingCapacity: false)
            }

            centralState.isScanning = true

            let serviceFilter: [CBUUID]? = config.serviceUuids.isEmpty ? nil : config.serviceUuids
            central.scanForPeripherals(
              withServices: serviceFilter,
              options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
            )

            if config.timeoutMs > 0 {
              centralState.scanTimer = BleTimer.makeOneShot(on: queue, delayMs: config.timeoutMs) {
                [weak self] in
                self?.stopScanOnQueue(notify: true)
              }
            }
            continuation.resume(returning: ())
          }
        }
      } catch let error as BleError {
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
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        queue.async { [self] in
          stopScanOnQueue(notify: true)
          continuation.resume()
        }
      }
    }
  }

  private func stopScanOnQueue(notify: Bool) {
    centralState.stopScanOnQueue(
      notify: notify,
      scanFinishedListeners: scanFinishedListeners,
      callbackQueue: callbackQueue
    )
  }

  // MARK: - Connection Management

  func connect(
    address: String,
    options: NativeBleConnectOptions
  ) throws -> Promise<NativeBleDevice> {
    // Extract Sendable primitives synchronously before crossing async boundary.
    let rawTimeoutMs = options.timeoutMs
    let serviceUuid = options.serviceUuid
    let writeCharUuid = options.writeCharacteristicUuid
    let notifyCharUuid = options.notifyCharacteristicUuid
    let rawMtu = options.mtu
    let autoRetry = options.autoRetry

    return Promise.async { [self] in
      do {
        try checkNotShutdown()
        let peripheralUuid = try BleValidation.parsePeripheralUuid(address)
        let canonicalAddress = peripheralUuid.uuidString
        let config = try BleConnectConfig(
          timeoutMs: rawTimeoutMs,
          serviceUuid: serviceUuid,
          writeCharacteristicUuid: writeCharUuid,
          notifyCharacteristicUuid: notifyCharUuid,
          mtu: rawMtu,
          autoRetry: autoRetry
        )

        let startEpoch = connectAbort.captureEpoch()
        let central = try await requirePoweredOnCentral()

        await connectGate.acquire("ble")
        defer { connectGate.release("ble") }

        try checkNotShutdown()
        if connectAbort.isAborted(since: startEpoch) {
          throw BleError.disconnected("BLE connection cancelled by disconnect()")
        }

        // Ensure any previously active connection finishes cancelling before connecting again.
        if connection.currentDeviceSnapshot() != nil {
          await connection.disconnectAndWait()
        }

        // Stop active BLE scan before connecting to reduce 2.4 GHz radio contention (Android parity)
        // and resolve the peripheral from cache or CoreBluetooth's known peripheral store.
        let resolved: (peripheral: CBPeripheral, name: String, rssi: Int) =
          try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
              stopScanOnQueue(notify: true)

              let meta = centralState.discoveredMeta[peripheralUuid]
              if let cached = centralState.discoveredPeripherals[peripheralUuid] {
                continuation.resume(
                  returning: (cached, meta?.name ?? cached.name ?? "", meta?.rssi ?? 0)
                )
                return
              }

              // Reconnect without re-scanning using CoreBluetooth's persisted peripheral registry.
              if let retrieved = central.retrievePeripherals(withIdentifiers: [peripheralUuid]).first
              {
                centralState.discoveredPeripherals[peripheralUuid] = retrieved
                continuation.resume(
                  returning: (retrieved, meta?.name ?? retrieved.name ?? "", meta?.rssi ?? 0)
                )
                return
              }

              continuation.resume(
                throwing: BleError.deviceNotFound(
                  "BLE peripheral \(canonicalAddress) not found. Scan for nearby printers first."
                )
              )
            }
          }

        let maxAttempts = config.autoRetry ? 2 : 1
        var lastError: Error?

        for attempt in 1...maxAttempts {
          try checkNotShutdown()
          if connectAbort.isAborted(since: startEpoch) {
            throw BleError.disconnected("BLE connection cancelled by disconnect()")
          }
          do {
            let snapshot = try await connection.connect(
              central: central,
              peripheral: resolved.peripheral,
              address: canonicalAddress,
              fallbackName: resolved.name,
              rssi: resolved.rssi,
              config: config
            )
            if connectAbort.isAborted(since: startEpoch) {
              await connection.disconnectAndWait()
              throw BleError.disconnected("BLE connection cancelled by disconnect()")
            }
            let nativeDevice = snapshot.toNative()
            for listener in connectedListeners.snapshot() {
              listener(nativeDevice)
            }
            return nativeDevice
          } catch {
            if connectAbort.isAborted(since: startEpoch) {
              await connection.disconnectAndWait()
              throw BleError.disconnected("BLE connection cancelled by disconnect()")
            }
            lastError = error
            let shouldRetry: Bool =
              if case .connectionFailed = (error as? BleError) {
                attempt < maxAttempts && !lock.withLock({ isShutdown }) && central.state == .poweredOn
              } else {
                false
              }

            if shouldRetry {
              await connection.disconnectAndWait()
              let completedBackoff = await connectAbort.sleepForRetry(
                delayMs: Int(BleConstants.autoRetryDelayNs / 1_000_000),
                on: queue,
                since: startEpoch
              )
              if !completedBackoff || connectAbort.isAborted(since: startEpoch) {
                throw BleError.disconnected("BLE connection cancelled by disconnect()")
              }
              continue
            }

            let reason = (error as? BleError)?.errorDescription ?? error.localizedDescription
            for listener in connectionFailedListeners.snapshot() {
              listener(canonicalAddress, reason)
            }
            throw error
          }
        }

        let fallback = lastError ?? BleError.connectionFailed("Failed to connect BLE printer \(canonicalAddress)")
        let reason = (fallback as? BleError)?.errorDescription ?? fallback.localizedDescription
        for listener in connectionFailedListeners.snapshot() {
          listener(canonicalAddress, reason)
        }
        throw fallback
      } catch let error as BleError {
        throw error.toRuntimeError()
      } catch {
        throw RuntimeError.error(
          withMessage: "[ESCPOS_ERR:CONNECTION_FAILED] \(error.localizedDescription)"
        )
      }
    }
  }

  func disconnect() throws -> Promise<Void> {
    connectAbort.signalDisconnect()
    return Promise.async { [self] in
      await connection.disconnectAndWait()
    }
  }

  func getConnectedDevice() throws -> Promise<Variant_NullType_NativeBleDevice> {
    return Promise.async { [self] in
      if let snapshot = connection.currentDeviceSnapshot() {
        return .second(snapshot.toNative())
      }
      return .first(.null)
    }
  }

  func getNegotiatedMtu() throws -> Double {
    Double(connection.currentMtu())
  }

  // MARK: - Data I/O

  func write(data: ArrayBuffer, options: NativeWriteOptions) throws -> Promise<Double> {
    // Copy JS-backed ArrayBuffer synchronously on the JS thread before dispatching async.
    let payload = TransportBytes.copyBytes(from: data)
    let rawChunkSize = options.chunkSize
    let rawDelayMs = options.delayMs

    return Promise.async { [self] in
      do {
        try checkNotShutdown()
        let config = try BleWriteConfig(chunkSize: rawChunkSize, delayMs: rawDelayMs)
        let written = try await connection.write(data: payload, config: config)
        return Double(written)
      } catch let error as BleError {
        throw error.toRuntimeError()
      } catch {
        throw RuntimeError.error(
          withMessage: "[ESCPOS_ERR:WRITE_FAILED] \(error.localizedDescription)"
        )
      }
    }
  }

  func read(timeoutMs: Double) throws -> Promise<ArrayBuffer> {
    let rawTimeoutMs = timeoutMs
    return Promise.async { [self] in
      do {
        try checkNotShutdown()
        let timeout = try BleValidation.parseNonNegativeInt(
          rawTimeoutMs,
          max: BleConstants.maxReadTimeoutMs,
          fieldName: "timeoutMs"
        )
        let bytes = try await connection.read(timeoutMs: timeout)
        return TransportBytes.makeArrayBuffer(from: bytes)
      } catch let error as BleError {
        throw error.toRuntimeError()
      } catch {
        throw RuntimeError.error(
          withMessage: "[ESCPOS_ERR:DISCONNECTED] \(error.localizedDescription)"
        )
      }
    }
  }

  // MARK: - Event Listeners

  func onDeviceFound(
    callback: @escaping (_ device: NativeBleDevice) -> Void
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
    callback: @escaping (_ device: NativeBleDevice) -> Void
  ) throws -> () -> Void {
    connectedListeners.add(callback)
  }

  func onDisconnected(
    callback: @escaping (_ address: String) -> Void
  ) throws -> () -> Void {
    disconnectedListeners.add(callback)
  }

  func onConnectionFailed(
    callback: @escaping (_ address: String, _ reason: String) -> Void
  ) throws -> () -> Void {
    connectionFailedListeners.add(callback)
  }

  func onBluetoothStateChanged(
    callback: @escaping (_ enabled: Bool) -> Void
  ) throws -> () -> Void {
    // If Bluetooth permission is already granted, ensure central is initialized so radio state
    // changes fire immediately; never prompt if authorization is `.notDetermined`.
    if BlePermissionHelpers.hasBluetoothUsageDescription()
      && CBManager.authorization == .allowedAlways
    {
      queue.async { [weak self] in
        self?.ensureCentralCreatedOnQueue()
      }
    }
    return stateChangedListeners.add(callback)
  }

  // MARK: - Lazy CBCentralManager Readiness & Delegate Handling

  private func requirePoweredOnCentral() async throws -> CBCentralManager {
    #if targetEnvironment(simulator)
    throw BleError.bluetoothUnsupported("Bluetooth Low Energy is not supported on iOS Simulator")
    #else
    guard BlePermissionHelpers.hasBluetoothUsageDescription() else {
      throw BlePermissionHelpers.missingUsageDescriptionError()
    }

    let auth = CBManager.authorization
    if auth == .denied || auth == .restricted {
      throw BlePermissionHelpers.permissionDeniedError()
    }

    let (central, state) = await ensureCentralState(allowPrompt: true)
    guard let central else {
      throw BleError.bluetoothUnsupported("Bluetooth Low Energy is unavailable on this device")
    }

    switch state {
    case .poweredOn:
      return central
    case .poweredOff:
      throw BleError.bluetoothDisabled("Bluetooth is disabled. Turn on Bluetooth in iOS Settings.")
    case .unauthorized:
      throw BlePermissionHelpers.permissionDeniedError()
    case .unsupported:
      lock.withLock { knownUnsupported = true }
      throw BleError.bluetoothUnsupported("Bluetooth Low Energy is not supported on this device")
    case .unknown, .resetting:
      throw BleError.bluetoothDisabled("Bluetooth is initializing or resetting; please retry.")
    @unknown default:
      throw BleError.internalError("Unexpected CoreBluetooth state (\(state.rawValue))")
    }
    #endif
  }

  private func ensureCentralState(
    allowPrompt: Bool
  ) async -> (CBCentralManager?, CBManagerState) {
    await withCheckedContinuation { continuation in
      queue.async { [self] in
        guard !lock.withLock({ isShutdown }) else {
          continuation.resume(returning: (nil, .unknown))
          return
        }

        if centralState.centralManager == nil {
          if !allowPrompt && CBManager.authorization != .allowedAlways {
            continuation.resume(returning: (nil, .unauthorized))
            return
          }
          ensureCentralCreatedOnQueue()
        }

        guard let central = centralState.centralManager else {
          continuation.resume(returning: (nil, .unsupported))
          return
        }

        if central.state != .unknown && central.state != .resetting {
          continuation.resume(returning: (central, central.state))
          return
        }

        let waiterId = centralState.nextWaiterId
        centralState.nextWaiterId &+= 1
        let useShortTimeout = BlePermissionHelpers.shouldUseShortCentralReadyTimeout(
          allowPrompt: allowPrompt,
          isNotDetermined: CBManager.authorization == .notDetermined
        )
        let stateStore = centralState
        let timer: DispatchSourceTimer? =
          if useShortTimeout {
            BleTimer.makeOneShot(
              on: queue,
              delayMs: BleConstants.centralReadyTimeoutMs
            ) { [weak stateStore] in
              guard let stateStore else { return }
              if let idx = stateStore.stateWaiters.firstIndex(where: { $0.id == waiterId }) {
                let entry = stateStore.stateWaiters.remove(at: idx)
                entry.timer?.cancel()
                entry.continuation.resume(
                  returning: (stateStore.centralManager, stateStore.centralManager?.state ?? .unknown)
                )
              }
            }
          } else {
            nil
          }
        centralState.stateWaiters.append((waiterId, timer, continuation))
      }
    }
  }

  private func ensureCentralCreatedOnQueue() {
    guard centralState.centralManager == nil, !lock.withLock({ isShutdown }) else { return }
    centralState.centralManager = CBCentralManager(
      delegate: centralBridge,
      queue: queue,
      options: [CBCentralManagerOptionShowPowerAlertKey: false]
    )
  }

  fileprivate func handleCentralStateUpdateOnQueue(_ central: CBCentralManager) {
    let state = central.state
    if state == .unsupported {
      lock.withLock { knownUnsupported = true }
    }

    if state != .unknown && state != .resetting && !centralState.stateWaiters.isEmpty {
      let waiters = centralState.stateWaiters
      centralState.stateWaiters.removeAll()
      for w in waiters {
        w.timer?.cancel()
        w.continuation.resume(returning: (central, state))
      }
    }

    if state == .poweredOff || state == .unauthorized || state == .unsupported {
      if centralState.isScanning {
        let code =
          state == .unauthorized
          ? BleConstants.errPermissionDenied
          : BleConstants.errBluetoothPoweredOff
        let reason =
          state == .unauthorized
          ? "Bluetooth permission revoked"
          : "Bluetooth was turned off during scan"
        let failedListeners = scanFailedListeners.snapshot()
        callbackQueue.async {
          for listener in failedListeners {
            listener(Double(code), reason)
          }
        }
        stopScanOnQueue(notify: true)
      }
      connection.handleRadioPoweredOffOnQueue()
    }

    let enabled = (state == .poweredOn)
    if centralState.lastReportedEnabled != enabled {
      centralState.lastReportedEnabled = enabled
      let listeners = stateChangedListeners.snapshot()
      callbackQueue.async {
        for listener in listeners {
          listener(enabled)
        }
      }
    }
  }

  fileprivate func handleDidDiscoverPeripheralOnQueue(
    _ peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi: NSNumber
  ) {
    guard centralState.isScanning else { return }

    let uuid = peripheral.identifier
    let address = uuid.uuidString
    let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
    let resolvedName = (advName?.isEmpty == false ? advName : nil) ?? peripheral.name ?? ""
    let cleanRssi = BleValidation.sanitizeRssi(rssi.intValue)

    centralState.discoveredPeripherals[uuid] = peripheral
    let existingName = centralState.discoveredMeta[uuid]?.name ?? ""
    let bestName = resolvedName.isEmpty ? existingName : resolvedName
    centralState.discoveredMeta[uuid] = (bestName, cleanRssi)

    let snapshot = BleDeviceSnapshot(
      name: bestName,
      address: address,
      rssi: cleanRssi,
      connected: connection.isConnectedTo(address: address)
    )
    let listeners = deviceFoundListeners.snapshot()
    callbackQueue.async {
      let nativeDevice = snapshot.toNative()
      for listener in listeners {
        listener(nativeDevice)
      }
    }
  }

  fileprivate func handleDidConnectOnQueue(_ peripheral: CBPeripheral) {
    connection.handleDidConnectOnQueue(peripheral)
  }

  fileprivate func handleDidFailToConnectOnQueue(_ peripheral: CBPeripheral, error: Error?) {
    connection.handleDidFailToConnectOnQueue(peripheral, error: error)
  }

  fileprivate func handleDidDisconnectOnQueue(_ peripheral: CBPeripheral, error: Error?) {
    connection.handleDidDisconnectOnQueue(peripheral, error: error)
  }
}

// MARK: - Queue-Confined CoreBluetooth Central State (Safe Across BleManager.deinit)

/// Owns all `BleManager.queue`-confined CoreBluetooth central state as a separate child object.
///
/// Separating this store from `BleManager` prevents Swift object resurrection during `deinit`
/// (e.g. Hermes GC finalization on React Native JS reload): `BleManager.cleanup()` calls
/// `centralState.shutdown(on: queue)` which captures `BleCentralState` (refcount >= 1), never
/// the dying `BleManager` instance.
final class BleCentralState: @unchecked Sendable {
  var centralManager: CBCentralManager?
  var lastReportedEnabled: Bool?
  var stateWaiters:
    [(
      id: UInt64,
      timer: DispatchSourceTimer?,
      continuation: CheckedContinuation<(CBCentralManager?, CBManagerState), Never>
    )] = []
  var nextWaiterId: UInt64 = 1

  var isScanning = false
  var scanTimer: DispatchSourceTimer?
  var discoveredPeripherals: [UUID: CBPeripheral] = [:]
  var discoveredMeta: [UUID: (name: String, rssi: Int)] = [:]

  func stopScanOnQueue(
    notify: Bool,
    scanFinishedListeners: BleListenerRegistry<() -> Void>?,
    callbackQueue: DispatchQueue?
  ) {
    scanTimer?.cancel()
    scanTimer = nil
    let wasScanning = isScanning
    isScanning = false

    if let central = centralManager, central.state == .poweredOn, central.isScanning {
      central.stopScan()
    }

    if notify && wasScanning, let listeners = scanFinishedListeners?.snapshot(), let callbackQueue {
      callbackQueue.async {
        for listener in listeners {
          listener()
        }
      }
    }
  }

  /// Asynchronously tears down all queue-confined CoreBluetooth resources without blocking the
  /// caller thread and without capturing `BleManager`.
  func shutdown(on queue: DispatchQueue) {
    queue.async { [self] in
      stopScanOnQueue(notify: false, scanFinishedListeners: nil, callbackQueue: nil)
      let waiters = stateWaiters
      stateWaiters.removeAll()
      for w in waiters {
        w.timer?.cancel()
        w.continuation.resume(returning: (nil, .unknown))
      }
      centralManager?.delegate = nil
      centralManager = nil
      discoveredPeripherals.removeAll(keepingCapacity: false)
      discoveredMeta.removeAll(keepingCapacity: false)
    }
  }
}

// MARK: - Objective-C CBCentralManagerDelegate Bridge

private final class CentralDelegateBridge: NSObject, CBCentralManagerDelegate {
  private weak var owner: BleManager?

  init(owner: BleManager) {
    self.owner = owner
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    owner?.handleCentralStateUpdateOnQueue(central)
  }

  func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi RSSI: NSNumber
  ) {
    owner?.handleDidDiscoverPeripheralOnQueue(
      peripheral,
      advertisementData: advertisementData,
      rssi: RSSI
    )
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    owner?.handleDidConnectOnQueue(peripheral)
  }

  func centralManager(
    _ central: CBCentralManager,
    didFailToConnect peripheral: CBPeripheral,
    error: Error?
  ) {
    owner?.handleDidFailToConnectOnQueue(peripheral, error: error)
  }

  func centralManager(
    _ central: CBCentralManager,
    didDisconnectPeripheral peripheral: CBPeripheral,
    error: Error?
  ) {
    owner?.handleDidDisconnectOnQueue(peripheral, error: error)
  }
}
