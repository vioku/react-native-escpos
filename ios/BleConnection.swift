@preconcurrency import CoreBluetooth
import Foundation

// MARK: - CoreBluetooth Peripheral Adapter & Connection State Machine

private final class CoreBluetoothTransportAdapter: BleSessionTransport {
  private let peripheral: CBPeripheral
  private let writeCharacteristic: CBCharacteristic
  private let requestedMtu: Int
  let prefersWriteWithoutResponse: Bool
  private let onMtuObserved: (Int) -> Void
  private let onCancel: () -> Void

  init(
    peripheral: CBPeripheral,
    writeCharacteristic: CBCharacteristic,
    prefersWriteWithoutResponse: Bool,
    requestedMtu: Int,
    onMtuObserved: @escaping (Int) -> Void,
    onCancel: @escaping () -> Void
  ) {
    self.peripheral = peripheral
    self.writeCharacteristic = writeCharacteristic
    self.prefersWriteWithoutResponse = prefersWriteWithoutResponse
    self.requestedMtu = requestedMtu
    self.onMtuObserved = onMtuObserved
    self.onCancel = onCancel
  }

  var canSendWriteWithoutResponse: Bool {
    peripheral.canSendWriteWithoutResponse
  }

  var maxWritePayloadLength: Int {
    let writeType: CBCharacteristicWriteType =
      prefersWriteWithoutResponse ? .withoutResponse : .withResponse
    let osMax = peripheral.maximumWriteValueLength(for: writeType)
    let effective = BleValidation.effectiveMaxPayload(
      osMaxWriteLength: osMax,
      requestedMtu: requestedMtu
    )
    onMtuObserved(max(BleConstants.defaultMtu, effective + BleConstants.attHeaderBytes))
    return effective
  }

  func writeChunk(_ data: Data, withoutResponse: Bool) {
    let type: CBCharacteristicWriteType = withoutResponse ? .withoutResponse : .withResponse
    peripheral.writeValue(data, for: writeCharacteristic, type: type)
  }

  func cancelTransport() {
    onCancel()
  }
}

/// Manages the active single-printer CoreBluetooth `CBPeripheral` lifecycle,
/// GATT service/characteristic discovery, CCCD notification setup, and delegates
/// serialized chunked write + coalesced read to `BleDataSession`.
final class BleConnection: @unchecked Sendable {
  private enum State {
    case disconnected
    case connecting
    case discoveringServices
    case discoveringCharacteristics
    case enablingNotifications
    case connected
  }

  private let queue: DispatchQueue
  private let callbackQueue: DispatchQueue
  private let stateLock = BleLock()
  private let onDisconnectedHandler: @Sendable (String) -> Void

  private var session: BleDataSession!
  private var delegateBridge: PeripheralDelegateBridge!

  // Lock-protected snapshots for synchronous queries (`getNegotiatedMtu`, `isConnectedTo`).
  private var lockedConnectedDevice: BleDeviceSnapshot?
  private var lockedNegotiatedMtu: Int = BleConstants.defaultMtu

  // Strictly confined to `self.queue`.
  private var isShutdown = false
  private var state: State = .disconnected
  private weak var activeCentral: CBCentralManager?
  private var activePeripheral: CBPeripheral?
  private var activeAddress: String?
  private var activeName: String = ""
  private var activeRssi: Int = 0
  private var activeConfig: BleConnectConfig?
  private var transportAdapter: CoreBluetoothTransportAdapter?

  private var connectContinuation: CheckedContinuation<BleDeviceSnapshot, Error>?
  private var connectTimer: DispatchSourceTimer?
  private var descriptorTimer: DispatchSourceTimer?
  private var mtuRefreshTimer: DispatchSourceTimer?
  private var pendingCharacteristicDiscoveries = 0
  private var writeCharacteristic: CBCharacteristic?
  private var notifyCharacteristic: CBCharacteristic?
  private var prefersWriteWithoutResponse = true
  private var disconnectNotified = false

  // Tracks pending `cancelPeripheralConnection` acknowledgements per peripheral UUID.
  // Crucially, `staleDisconnectAllowance` is NOT cleared when the 1.5 s waiter timer expires:
  // if a fresh `connect()` to the same `CBPeripheral` starts and a late `didDisconnectPeripheral`
  // from the old cancel arrives while still `.connecting`, it is absorbed instead of killing
  // the new connection. Once `didConnect` succeeds for the new connection, the allowance is cleared.
  private var disconnectTracker = BleDisconnectTracker()
  private var disconnectWaiters: [UUID: (timer: DispatchSourceTimer, continuations: [CheckedContinuation<Void, Never>])] = [:]

  init(
    queue: DispatchQueue,
    callbackQueue: DispatchQueue,
    onDisconnected: @escaping @Sendable (String) -> Void
  ) {
    self.queue = queue
    self.callbackQueue = callbackQueue
    self.onDisconnectedHandler = onDisconnected

    self.session = BleDataSession(queue: queue) { [weak self] in
      self?.closeOnQueue(
        notify: true,
        error: BleError.disconnected("BLE printer connection stalled and was closed")
      )
    }
    self.delegateBridge = PeripheralDelegateBridge(owner: self)
  }

  // MARK: - Synchronous Lock-Protected Accessors

  func currentDeviceSnapshot() -> BleDeviceSnapshot? {
    stateLock.withLock { lockedConnectedDevice }
  }

  func isConnectedTo(address: String) -> Bool {
    stateLock.withLock {
      guard let dev = lockedConnectedDevice else { return false }
      return dev.address.caseInsensitiveCompare(address) == .orderedSame
    }
  }

  func currentMtu() -> Int {
    stateLock.withLock { lockedNegotiatedMtu }
  }

  // MARK: - Connect / Disconnect / I/O

  func connect(
    central: CBCentralManager,
    peripheral: CBPeripheral,
    address: String,
    fallbackName: String,
    rssi: Int,
    config: BleConnectConfig
  ) async throws -> BleDeviceSnapshot {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<BleDeviceSnapshot, Error>) in
      queue.async { [self] in
        guard !isShutdown else {
          continuation.resume(throwing: BleError.disconnected("BLE manager is shut down"))
          return
        }

        // Replace any existing connection cleanly without emitting a spurious failure.
        if activePeripheral != nil {
          closeOnQueue(
            notify: true,
            error: BleError.disconnected("Replaced by a new BLE connection")
          )
        }

        state = .connecting
        activeCentral = central
        activePeripheral = peripheral
        activeAddress = address
        activeName = peripheral.name ?? fallbackName
        activeRssi = rssi
        activeConfig = config
        writeCharacteristic = nil
        notifyCharacteristic = nil
        pendingCharacteristicDiscoveries = 0
        disconnectNotified = false
        connectContinuation = continuation

        peripheral.delegate = delegateBridge

        connectTimer = BleTimer.makeOneShot(on: queue, delayMs: config.timeoutMs) { [weak self] in
          guard let self else { return }
          guard self.state != .connected && self.state != .disconnected else { return }
          let phase: String
          switch self.state {
          case .connecting:
            phase = "connecting to"
          case .discoveringServices:
            phase = "discovering BLE services for"
          case .discoveringCharacteristics:
            phase = "discovering BLE characteristics for"
          case .enablingNotifications:
            phase = "enabling BLE notifications for"
          default:
            phase = "connecting to"
          }
          let err = BleError.connectionTimeout(
            "Timed out \(phase) BLE printer \(address) after \(config.timeoutMs)ms"
          )
          self.failConnectOnQueue(err)
        }

        // If a prior cancel allowance is still live for this peripheral, extend its TTL to cover
        // this fresh connect's full timeout window (e.g. up to 120 s) so a late disconnect from
        // the previous cancel can never kill a slow fresh connection attempt.
        disconnectTracker.extendAllowance(
          for: peripheral.identifier,
          minRemainingNs: UInt64(max(config.timeoutMs, 0)) * 1_000_000
        )

        central.connect(peripheral, options: nil)
      }
    }
  }

  func write(data: Data, config: BleWriteConfig) async throws -> Int {
    try await session.write(data: data, config: config)
  }

  func read(timeoutMs: Int) async throws -> Data {
    try await session.read(timeoutMs: timeoutMs)
  }

  /// Closes any active BLE connection and suspends until CoreBluetooth delivers
  /// `didDisconnectPeripheral` (bounded by 1.5 s) so an immediate follow-up `Ble.connect()`
  /// to the same peripheral never races with a stale disconnect callback.
  func disconnectAndWait() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      queue.async { [self] in
        guard let peripheral = activePeripheral else {
          continuation.resume()
          return
        }
        let central = activeCentral
        let needsAsyncCancel =
          central != nil
          && central?.state == .poweredOn
          && (peripheral.state == .connected || peripheral.state == .connecting)
        let peripheralId = peripheral.identifier

        if needsAsyncCancel, let central {
          disconnectTracker.recordCancel(for: peripheralId)
          if var existing = disconnectWaiters[peripheralId] {
            existing.continuations.append(continuation)
            disconnectWaiters[peripheralId] = existing
          } else {
            let timer = BleTimer.makeOneShot(
              on: queue,
              delayMs: BleConstants.disconnectTimeoutMs
            ) { [weak self] in
              // Waiter timed out: resume callers, but keep `disconnectTracker` allowance intact
              // so a late `didDisconnectPeripheral` cannot kill a subsequent fresh `connect()`.
              self?.resumeDisconnectWaitersOnQueue(for: peripheralId)
            }
            disconnectWaiters[peripheralId] = (timer, [continuation])
          }
          closeOnQueue(
            notify: true,
            error: BleError.disconnected("BLE printer disconnected"),
            cancelPeripheral: false
          )
          central.cancelPeripheralConnection(peripheral)
        } else {
          closeOnQueue(
            notify: true,
            error: BleError.disconnected("BLE printer disconnected")
          )
          continuation.resume()
        }
      }
    }
  }

  /// Non-blocking silent teardown for `dispose()` / `deinit` / app termination.
  func shutdown() {
    queue.async { [self] in
      isShutdown = true
      closeOnQueue(
        notify: false,
        error: BleError.disconnected("BLE manager is shut down")
      )
      let allWaiters = disconnectWaiters
      disconnectWaiters.removeAll()
      disconnectTracker.reset()
      for (_, entry) in allWaiters {
        entry.timer.cancel()
        for cont in entry.continuations {
          cont.resume()
        }
      }
    }
  }

  func handleRadioPoweredOffOnQueue() {
    guard activePeripheral != nil || connectContinuation != nil else { return }
    let err = BleError.bluetoothDisabled("Bluetooth was turned off")
    if connectContinuation != nil {
      failConnectOnQueue(err)
    } else {
      closeOnQueue(notify: true, error: BleError.disconnected("Bluetooth was turned off"))
    }
  }

  // MARK: - CBCentralManager Connection Callbacks (Invoked on `self.queue`)

  func handleDidConnectOnQueue(_ peripheral: CBPeripheral) {
    guard peripheral === activePeripheral, state == .connecting, let config = activeConfig else {
      return
    }
    // New connection succeeded: any subsequent `didDisconnect` belongs to this live connection.
    disconnectTracker.recordDidConnect(for: peripheral.identifier)
    state = .discoveringServices
    // Discover all services when an explicit cross-service notifyCharacteristicUuid is specified.
    let serviceFilter: [CBUUID]? =
      config.notifyCharacteristicUuid != nil ? nil : config.serviceUuid.map { [$0] }
    peripheral.discoverServices(serviceFilter)
  }

  func handleDidFailToConnectOnQueue(_ peripheral: CBPeripheral, error: Error?) {
    let hasActiveWaiter = disconnectWaiters[peripheral.identifier] != nil
    if disconnectTracker.shouldConsumeDidFailToConnect(
      for: peripheral.identifier,
      hasActiveWaiter: hasActiveWaiter,
      isConnectingActivePeripheral: (peripheral === activePeripheral && state == .connecting)
    ) {
      resumeDisconnectWaitersOnQueue(for: peripheral.identifier)
      return
    }
    guard peripheral === activePeripheral else { return }
    let detail = error?.localizedDescription ?? "Unknown CoreBluetooth connection error"
    failConnectOnQueue(
      .connectionFailed("BLE connection failed for \(activeAddress ?? peripheral.identifier.uuidString): \(detail)")
    )
  }

  func handleDidDisconnectOnQueue(_ peripheral: CBPeripheral, error: Error?) {
    let isActive = (peripheral === activePeripheral)
    let hasActiveWaiter = disconnectWaiters[peripheral.identifier] != nil
    if disconnectTracker.shouldConsumeDidDisconnect(
      for: peripheral.identifier,
      hasActiveWaiter: hasActiveWaiter,
      isConnectingActivePeripheral: (isActive && state == .connecting),
      hasActivePeripheral: isActive
    ) {
      resumeDisconnectWaitersOnQueue(for: peripheral.identifier)
      return
    }
    guard isActive else { return }
    if connectContinuation != nil {
      let detail = error?.localizedDescription ?? "Disconnected during BLE setup"
      failConnectOnQueue(
        .connectionFailed("BLE printer disconnected during setup: \(detail)")
      )
      return
    }
    let detail = error.map { " (\($0.localizedDescription))" } ?? ""
    closeOnQueue(
      notify: true,
      error: BleError.disconnected("BLE printer disconnected\(detail)")
    )
  }

  private func resumeDisconnectWaitersOnQueue(for peripheralId: UUID) {
    guard let entry = disconnectWaiters.removeValue(forKey: peripheralId) else { return }
    entry.timer.cancel()
    for cont in entry.continuations {
      cont.resume()
    }
  }

  // MARK: - CBPeripheralDelegate Callbacks (Invoked on `self.queue`)

  fileprivate func handleDidDiscoverServicesOnQueue(_ peripheral: CBPeripheral, error: Error?) {
    guard peripheral === activePeripheral, state == .discoveringServices, let config = activeConfig
    else {
      return
    }

    if let error {
      failConnectOnQueue(
        .connectionFailed("BLE service discovery failed: \(error.localizedDescription)")
      )
      return
    }

    let allServices = peripheral.services ?? []
    guard !allServices.isEmpty else {
      failConnectOnQueue(
        .connectionFailed("No GATT services discovered on BLE printer \(activeAddress ?? "")")
      )
      return
    }

    let targetServices: [CBService]
    if let explicit = config.serviceUuid, config.notifyCharacteristicUuid == nil {
      targetServices = allServices.filter { $0.uuid == explicit }
    } else {
      let filtered = allServices.filter { !BleGattUuids.excludedSystemServices.contains($0.uuid) }
      targetServices = filtered.isEmpty ? allServices : filtered
    }

    guard !targetServices.isEmpty else {
      failConnectOnQueue(
        .connectionFailed(
          "Requested BLE service UUID \(config.serviceUuid?.uuidString ?? "") not found on \(activeAddress ?? "")"
        )
      )
      return
    }

    state = .discoveringCharacteristics
    pendingCharacteristicDiscoveries = targetServices.count
    for svc in targetServices {
      peripheral.discoverCharacteristics(nil, for: svc)
    }
  }

  fileprivate func handleDidDiscoverCharacteristicsOnQueue(
    _ peripheral: CBPeripheral,
    service: CBService,
    error: Error?
  ) {
    guard peripheral === activePeripheral, state == .discoveringCharacteristics else { return }

    pendingCharacteristicDiscoveries -= 1
    if pendingCharacteristicDiscoveries > 0 {
      return
    }

    finalizeCharacteristicSelectionOnQueue(peripheral)
  }

  private func finalizeCharacteristicSelectionOnQueue(_ peripheral: CBPeripheral) {
    guard let config = activeConfig else { return }
    let cbServices = peripheral.services ?? []
    let descriptors: [BleServiceDescriptor] = cbServices.map { svc in
      let chars = (svc.characteristics ?? []).map { ch in
        BleCharacteristicDescriptor(
          uuid: ch.uuid,
          flags: BleCharacteristicFlags(cbProperties: ch.properties)
        )
      }
      return BleServiceDescriptor(uuid: svc.uuid, characteristics: chars)
    }

    guard let selectedWrite = BleGattSelector.selectWriteCharacteristic(
      services: descriptors,
      explicitService: config.serviceUuid,
      explicitChar: config.writeCharacteristicUuid
    ) else {
      failConnectOnQueue(
        .connectionFailed(
          "No writable BLE characteristic found on \(activeAddress ?? peripheral.identifier.uuidString). "
            + "Provide explicit serviceUuid / writeCharacteristicUuid if your printer uses custom UUIDs."
        )
      )
      return
    }

    guard let cbWriteService = cbServices.first(where: { $0.uuid == selectedWrite.serviceUuid }),
          let cbWriteChar = (cbWriteService.characteristics ?? []).first(where: {
            $0.uuid == selectedWrite.characteristicUuid
          })
    else {
      failConnectOnQueue(.connectionFailed("Resolved BLE write characteristic is unavailable"))
      return
    }

    writeCharacteristic = cbWriteChar
    prefersWriteWithoutResponse = selectedWrite.prefersWithoutResponse

    let selectedNotify = BleGattSelector.selectNotifyCharacteristic(
      services: descriptors,
      activeServiceUuid: selectedWrite.serviceUuid,
      explicitNotify: config.notifyCharacteristicUuid
    )

    if let selectedNotify,
       let cbNotifySvc = cbServices.first(where: { $0.uuid == selectedNotify.serviceUuid }),
       let cbNotifyChar = (cbNotifySvc.characteristics ?? []).first(where: {
         $0.uuid == selectedNotify.characteristicUuid
       })
    {
      notifyCharacteristic = cbNotifyChar
      state = .enablingNotifications

      // Best-effort bounded wait for CCCD notification enable before completing connect()
      // so the very first print chunk never collides with descriptor setup.
      let waitMs = min(config.timeoutMs, BleConstants.descriptorTimeoutMs)
      descriptorTimer = BleTimer.makeOneShot(on: queue, delayMs: waitMs) { [weak self] in
        guard let self, self.state == .enablingNotifications else { return }
        self.descriptorTimer?.cancel()
        self.descriptorTimer = nil
        self.completeConnectOnQueue()
      }
      peripheral.setNotifyValue(true, for: cbNotifyChar)
    } else {
      completeConnectOnQueue()
    }
  }

  fileprivate func handleDidUpdateNotificationStateOnQueue(
    _ peripheral: CBPeripheral,
    characteristic: CBCharacteristic,
    error: Error?
  ) {
    guard peripheral === activePeripheral,
          state == .enablingNotifications,
          characteristic === notifyCharacteristic
    else {
      return
    }
    descriptorTimer?.cancel()
    descriptorTimer = nil
    // Notification enable is best-effort for two-way read(); finish connect even if unsupported.
    completeConnectOnQueue()
  }

  fileprivate func handleDidWriteValueOnQueue(
    _ peripheral: CBPeripheral,
    characteristic: CBCharacteristic,
    error: Error?
  ) {
    guard peripheral === activePeripheral, characteristic === writeCharacteristic else { return }
    session.handleDidWriteValueOnQueue(error: error)
  }

  fileprivate func handleIsReadyToSendWriteWithoutResponseOnQueue(_ peripheral: CBPeripheral) {
    guard peripheral === activePeripheral else { return }
    session.handleIsReadyToSendWriteWithoutResponseOnQueue()
  }

  fileprivate func handleDidUpdateValueOnQueue(
    _ peripheral: CBPeripheral,
    characteristic: CBCharacteristic,
    error: Error?
  ) {
    guard peripheral === activePeripheral,
          characteristic === notifyCharacteristic,
          error == nil,
          let value = characteristic.value
    else {
      return
    }
    session.handleIncomingNotificationOnQueue(value)
  }

  // MARK: - Internal State Completion & Teardown

  private func completeConnectOnQueue() {
    guard let peripheral = activePeripheral,
          let writeChar = writeCharacteristic,
          let address = activeAddress,
          let config = activeConfig
    else {
      failConnectOnQueue(.disconnected("BLE connection closed during setup"))
      return
    }

    connectTimer?.cancel()
    connectTimer = nil
    descriptorTimer?.cancel()
    descriptorTimer = nil

    let adapter = CoreBluetoothTransportAdapter(
      peripheral: peripheral,
      writeCharacteristic: writeChar,
      prefersWriteWithoutResponse: prefersWriteWithoutResponse,
      requestedMtu: config.mtu,
      onMtuObserved: { [weak self] observedMtu in
        self?.stateLock.withLock {
          self?.lockedNegotiatedMtu = observedMtu
        }
      },
      onCancel: { [weak self] in
        self?.closeOnQueue(
          notify: true,
          error: BleError.disconnected("BLE printer connection closed")
        )
      }
    )
    transportAdapter = adapter
    session.activateOnQueue(transport: adapter)

    let mtu = max(BleConstants.defaultMtu, adapter.maxWritePayloadLength + BleConstants.attHeaderBytes)
    let resolvedName = peripheral.name ?? activeName
    let snapshot = BleDeviceSnapshot(
      name: resolvedName,
      address: address,
      rssi: activeRssi,
      connected: true
    )

    state = .connected
    stateLock.withLock {
      lockedConnectedDevice = snapshot
      lockedNegotiatedMtu = mtu
    }

    // iOS ATT MTU exchange can settle slightly after characteristic discovery; refresh once.
    mtuRefreshTimer?.cancel()
    mtuRefreshTimer = BleTimer.makeOneShot(
      on: queue,
      delayMs: BleConstants.postConnectMtuRefreshMs
    ) { [weak self] in
      guard let self, self.state == .connected, let activeAdapter = self.transportAdapter else {
        return
      }
      _ = activeAdapter.maxWritePayloadLength
    }

    let cont = connectContinuation
    connectContinuation = nil
    cont?.resume(returning: snapshot)
  }

  private func failConnectOnQueue(_ error: BleError) {
    let cont = connectContinuation
    connectContinuation = nil
    closeOnQueue(notify: false, error: error)
    cont?.resume(throwing: error)
  }

  private func closeOnQueue(notify: Bool, error: BleError, cancelPeripheral: Bool = true) {
    let wasConnected = (state == .connected)
    let prevAddress = activeAddress

    connectTimer?.cancel()
    connectTimer = nil
    descriptorTimer?.cancel()
    descriptorTimer = nil
    mtuRefreshTimer?.cancel()
    mtuRefreshTimer = nil

    if let cont = connectContinuation {
      connectContinuation = nil
      cont.resume(throwing: error)
    }

    let peripheral = activePeripheral
    let central = activeCentral
    activePeripheral = nil
    activeAddress = nil
    activeConfig = nil
    writeCharacteristic = nil
    notifyCharacteristic = nil
    transportAdapter = nil
    pendingCharacteristicDiscoveries = 0
    state = .disconnected

    stateLock.withLock {
      lockedConnectedDevice = nil
      lockedNegotiatedMtu = BleConstants.defaultMtu
    }

    session.deactivateOnQueue(error: error)

    if let peripheral {
      peripheral.delegate = nil
      if cancelPeripheral, let central, central.state == .poweredOn,
         peripheral.state == .connected || peripheral.state == .connecting
      {
        disconnectTracker.recordCancel(for: peripheral.identifier)
        central.cancelPeripheralConnection(peripheral)
      }
    }

    if notify && wasConnected && !disconnectNotified, let addr = prevAddress {
      disconnectNotified = true
      let handler = onDisconnectedHandler
      callbackQueue.async {
        handler(addr)
      }
    }
  }
}

// MARK: - Objective-C CBPeripheralDelegate Bridge

private final class PeripheralDelegateBridge: NSObject, CBPeripheralDelegate {
  private weak var owner: BleConnection?

  init(owner: BleConnection) {
    self.owner = owner
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    owner?.handleDidDiscoverServicesOnQueue(peripheral, error: error)
  }

  func peripheral(
    _ peripheral: CBPeripheral,
    didDiscoverCharacteristicsFor service: CBService,
    error: Error?
  ) {
    owner?.handleDidDiscoverCharacteristicsOnQueue(peripheral, service: service, error: error)
  }

  func peripheral(
    _ peripheral: CBPeripheral,
    didUpdateNotificationStateFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    owner?.handleDidUpdateNotificationStateOnQueue(
      peripheral,
      characteristic: characteristic,
      error: error
    )
  }

  func peripheral(
    _ peripheral: CBPeripheral,
    didWriteValueFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    owner?.handleDidWriteValueOnQueue(peripheral, characteristic: characteristic, error: error)
  }

  func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
    owner?.handleIsReadyToSendWriteWithoutResponseOnQueue(peripheral)
  }

  func peripheral(
    _ peripheral: CBPeripheral,
    didUpdateValueFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    owner?.handleDidUpdateValueOnQueue(peripheral, characteristic: characteristic, error: error)
  }
}
