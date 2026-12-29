@preconcurrency import CoreBluetooth
import Foundation
import NitroModules

// Reuse verified iOS 15.1+ synchronization & timer primitives from TcpTypes.
typealias BleLock = TcpUnfairLock
typealias BleAsyncGate = TcpPerKeyAsyncGate
typealias BleListenerRegistry = TcpListenerRegistry
typealias BleTimer = TcpTimer

// MARK: - Constants

enum BleConstants {
  static let defaultTimeoutMs = 10_000
  static let maxScanTimeoutMs = 300_000
  static let maxConnectTimeoutMs = 120_000
  static let defaultReadTimeoutMs = 1_000
  static let maxReadTimeoutMs = 600_000
  static let writeChunkTimeoutMs = 5_000
  static let descriptorTimeoutMs = 2_000
  static let disconnectTimeoutMs = 1_500
  static let centralReadyTimeoutMs = 5_000
  static let autoRetryDelayNs: UInt64 = 250_000_000
  static let postConnectMtuRefreshMs = 150

  static let readCoalesceMs = 20
  static let maxReadCoalesceTotalMs = 500
  static let maxReadQueuePackets = 256
  static let maxReadBufferBytes = 64 * 1024

  static let defaultMtu = 23
  static let maxAttMtu = 517
  static let attHeaderBytes = 3
  static let minBlePayload = 20
  static let maxChunkSize = 65_536
  static let maxWriteDelayMs = 60_000

  static let rssiUnavailableSentinel = 127
  static let errBluetoothPoweredOff = -1
  static let errPermissionDenied = -2
}

// MARK: - Well-Known Thermal Printer GATT UUIDs (Priority Only, Not a Whitelist)

enum BleGattUuids {
  /// Standard non-printer GATT services skipped during universal fallback discovery.
  static let excludedSystemServices: [CBUUID] = [
    CBUUID(string: "1800"), // Generic Access
    CBUUID(string: "1801"), // Generic Attribute
    CBUUID(string: "180A"), // Device Information
    CBUUID(string: "180F"), // Battery Service
  ]

  /// Well-known thermal printer BLE service UUIDs in preference order (matching Android + HM-10/NUS).
  static let knownServiceUuids: [CBUUID] = [
    CBUUID(string: "000018F0-0000-1000-8000-00805F9B34FB"),
    CBUUID(string: "0000FFF0-0000-1000-8000-00805F9B34FB"),
    CBUUID(string: "49535343-FE7D-4AE5-8FA9-9FAFD205E455"),
    CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2"),
    CBUUID(string: "0000AE30-0000-1000-8000-00805F9B34FB"),
    CBUUID(string: "0000FFE0-0000-1000-8000-00805F9B34FB"),
    CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"),
  ]

  /// Well-known thermal printer BLE write characteristic UUIDs in preference order.
  static let knownWriteCharacteristicUuids: [CBUUID] = [
    CBUUID(string: "00002AF1-0000-1000-8000-00805F9B34FB"),
    CBUUID(string: "0000FFF2-0000-1000-8000-00805F9B34FB"),
    CBUUID(string: "49535343-8841-43F4-A8D4-ECBE34729BB3"),
    CBUUID(string: "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"),
    CBUUID(string: "0000AE01-0000-1000-8000-00805F9B34FB"),
    CBUUID(string: "0000FFE1-0000-1000-8000-00805F9B34FB"),
    CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"),
  ]
}

// MARK: - Structured Error Model

enum BleError: Error, LocalizedError, Sendable {
  case bluetoothUnsupported(String)
  case bluetoothDisabled(String)
  case permissionDenied(String)
  case deviceNotFound(String)
  case invalidArgument(String)
  case connectionTimeout(String)
  case connectionFailed(String)
  case disconnected(String)
  case writeFailed(String)
  case internalError(String)

  var code: String {
    switch self {
    case .bluetoothUnsupported: return "BLUETOOTH_UNSUPPORTED"
    case .bluetoothDisabled: return "BLUETOOTH_DISABLED"
    case .permissionDenied: return "PERMISSION_DENIED"
    case .deviceNotFound: return "DEVICE_NOT_FOUND"
    case .invalidArgument: return "INVALID_ARGUMENT"
    case .connectionTimeout: return "CONNECTION_TIMEOUT"
    case .connectionFailed: return "CONNECTION_FAILED"
    case .disconnected: return "DISCONNECTED"
    case .writeFailed: return "WRITE_FAILED"
    case .internalError: return "INTERNAL_ERROR"
    }
  }

  var message: String {
    switch self {
    case .bluetoothUnsupported(let msg),
         .bluetoothDisabled(let msg),
         .permissionDenied(let msg),
         .deviceNotFound(let msg),
         .invalidArgument(let msg),
         .connectionTimeout(let msg),
         .connectionFailed(let msg),
         .disconnected(let msg),
         .writeFailed(let msg),
         .internalError(let msg):
      return msg
    }
  }

  var errorDescription: String? {
    "[ESCPOS_ERR:\(code)] \(message)"
  }

  func toRuntimeError() -> Error {
    RuntimeError.error(withMessage: errorDescription ?? "[ESCPOS_ERR:\(code)] \(message)")
  }
}

// MARK: - Value Types & Validated Configs

struct BleDeviceSnapshot: Sendable {
  let name: String
  let address: String
  let rssi: Int
  let connected: Bool

  func toNative() -> NativeBleDevice {
    NativeBleDevice(
      name: name,
      address: address,
      rssi: Double(rssi),
      connected: connected
    )
  }
}

struct BleScanConfig: Sendable {
  let timeoutMs: Int
  let serviceUuids: [CBUUID]

  init(timeoutMs: Double, rawServiceUuids: [String]) throws {
    self.timeoutMs = try BleValidation.parseNonNegativeInt(
      timeoutMs,
      max: BleConstants.maxScanTimeoutMs,
      fieldName: "timeoutMs"
    )
    var parsed: [CBUUID] = []
    parsed.reserveCapacity(rawServiceUuids.count)
    for raw in rawServiceUuids {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty { continue }
      parsed.append(try BleValidation.parseCbuuid(trimmed, fieldName: "serviceUuids"))
    }
    self.serviceUuids = parsed
  }
}

struct BleConnectConfig: Sendable {
  let timeoutMs: Int
  let serviceUuid: CBUUID?
  let writeCharacteristicUuid: CBUUID?
  let notifyCharacteristicUuid: CBUUID?
  let mtu: Int
  let autoRetry: Bool

  init(
    timeoutMs: Double,
    serviceUuid: String,
    writeCharacteristicUuid: String,
    notifyCharacteristicUuid: String,
    mtu: Double,
    autoRetry: Bool
  ) throws {
    let parsedTimeout = try BleValidation.parseNonNegativeInt(
      timeoutMs,
      max: BleConstants.maxConnectTimeoutMs,
      fieldName: "timeoutMs"
    )
    self.timeoutMs = parsedTimeout > 0 ? parsedTimeout : BleConstants.defaultTimeoutMs
    self.serviceUuid = try BleValidation.parseOptionalCbuuid(
      serviceUuid,
      fieldName: "serviceUuid"
    )
    self.writeCharacteristicUuid = try BleValidation.parseOptionalCbuuid(
      writeCharacteristicUuid,
      fieldName: "writeCharacteristicUuid"
    )
    self.notifyCharacteristicUuid = try BleValidation.parseOptionalCbuuid(
      notifyCharacteristicUuid,
      fieldName: "notifyCharacteristicUuid"
    )

    let parsedMtu = try BleValidation.parseNonNegativeInt(
      mtu,
      max: BleConstants.maxAttMtu,
      fieldName: "mtu"
    )
    if parsedMtu != 0 && parsedMtu < BleConstants.defaultMtu {
      throw BleError.invalidArgument(
        "mtu must be 0 (auto) or an integer in \(BleConstants.defaultMtu)...\(BleConstants.maxAttMtu) (received \(mtu))"
      )
    }
    self.mtu = parsedMtu
    self.autoRetry = autoRetry
  }
}

struct BleWriteConfig: Sendable {
  let chunkSize: Int
  let delayMs: Int

  init(chunkSize: Double, delayMs: Double) throws {
    self.chunkSize = try BleValidation.parseNonNegativeInt(
      chunkSize,
      max: BleConstants.maxChunkSize,
      fieldName: "chunkSize"
    )
    self.delayMs = try BleValidation.parseNonNegativeInt(
      delayMs,
      max: BleConstants.maxWriteDelayMs,
      fieldName: "delayMs"
    )
  }
}

// MARK: - Validation & Permission Helpers

enum BleValidation {
  /// Validates a finite non-negative integer, clamping huge finite values in the Double domain
  /// before converting to `Int` to avoid Swift integer overflow traps.
  static func parseNonNegativeInt(
    _ value: Double,
    max maxValue: Int,
    fieldName: String
  ) throws -> Int {
    try TransportValidation.parseNonNegativeInt(
      value,
      max: maxValue,
      fieldName: fieldName,
      makeError: BleError.invalidArgument
    )
  }

  /// Validates an iOS CoreBluetooth peripheral identifier (`CBPeripheral.identifier` RFC-4122 UUID).
  static func parsePeripheralUuid(_ rawAddress: String) throws -> UUID {
    let trimmed = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let uuid = UUID(uuidString: trimmed) else {
      throw BleError.invalidArgument(
        "Invalid iOS BLE peripheral UUID: \"\(rawAddress)\". "
          + "Use the `device.address` UUID returned by Ble.startScan()."
      )
    }
    return uuid
  }

  /// Validates 16-bit (`4 hex`), 32-bit (`8 hex`), or 128-bit (`8-4-4-4-12 hex`) BLE UUID syntax
  /// BEFORE invoking `CBUUID(string:)` (which otherwise throws an uncatchable ObjC NSException!).
  static func isValidBleUuidString(_ raw: String) -> Bool {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let len = trimmed.count
    if len == 4 || len == 8 {
      return trimmed.allSatisfy(\.isHexDigit)
    }
    if len == 36 {
      return UUID(uuidString: trimmed) != nil
    }
    return false
  }

  static func parseCbuuid(_ raw: String, fieldName: String) throws -> CBUUID {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard isValidBleUuidString(trimmed) else {
      throw BleError.invalidArgument(
        "Invalid BLE UUID for \(fieldName): \"\(raw)\" (expected 4-hex, 8-hex, or 36-char RFC-4122 UUID)"
      )
    }
    return CBUUID(string: trimmed)
  }

  static func parseOptionalCbuuid(_ raw: String, fieldName: String) throws -> CBUUID? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return nil }
    return try parseCbuuid(trimmed, fieldName: fieldName)
  }

  static func sanitizeRssi(_ raw: Int) -> Int {
    // CoreBluetooth reports 127 when RSSI is unavailable.
    raw == BleConstants.rssiUnavailableSentinel ? 0 : raw
  }

  /// Computes effective write payload length given iOS `maximumWriteValueLength(for:)` and
  /// optional consumer MTU cap (`0` = use full OS-negotiated length).
  static func effectiveMaxPayload(osMaxWriteLength: Int, requestedMtu: Int) -> Int {
    let safeOs = max(BleConstants.minBlePayload, osMaxWriteLength)
    guard requestedMtu >= BleConstants.defaultMtu else {
      return safeOs
    }
    let requestedPayload = max(BleConstants.minBlePayload, requestedMtu - BleConstants.attHeaderBytes)
    return min(safeOs, requestedPayload)
  }
}

enum BlePermissionHelpers {
  static func hasBluetoothUsageDescription(bundle: Bundle = .main) -> Bool {
    let value = bundle.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") as? String
    return hasBluetoothUsageDescription(value: value)
  }

  static func hasBluetoothUsageDescription(value: String?) -> Bool {
    guard let value else { return false }
    return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  static func missingUsageDescriptionError() -> BleError {
    .permissionDenied(
      "Missing NSBluetoothAlwaysUsageDescription in Info.plist. "
        + "Add NSBluetoothAlwaysUsageDescription to your app's Info.plist before using BLE on iOS."
    )
  }

  static func permissionDeniedError() -> BleError {
    .permissionDenied(
      "Bluetooth permission denied. Enable Bluetooth access for this app in iOS Settings."
    )
  }

  /// Returns `false` when iOS is actively presenting the first-time Bluetooth permission
  /// dialog (`.notDetermined`), so we do NOT prematurely time out after 5 seconds while
  /// the user is still reading the system alert.
  static func shouldUseShortCentralReadyTimeout(
    allowPrompt: Bool,
    isNotDetermined: Bool
  ) -> Bool {
    !(allowPrompt && isNotDetermined)
  }
}

// MARK: - Pure GATT Characteristic Selection Model (100% Unit-Testable)

struct BleCharacteristicFlags: OptionSet, Sendable {
  let rawValue: UInt8

  static let write = BleCharacteristicFlags(rawValue: 1 << 0)
  static let writeWithoutResponse = BleCharacteristicFlags(rawValue: 1 << 1)
  static let notify = BleCharacteristicFlags(rawValue: 1 << 2)
  static let indicate = BleCharacteristicFlags(rawValue: 1 << 3)

  var isWritable: Bool {
    contains(.writeWithoutResponse) || contains(.write)
  }

  var isNotifiable: Bool {
    contains(.notify) || contains(.indicate)
  }

  init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  init(cbProperties: CBCharacteristicProperties) {
    var flags: BleCharacteristicFlags = []
    if cbProperties.contains(.write) { flags.insert(.write) }
    if cbProperties.contains(.writeWithoutResponse) { flags.insert(.writeWithoutResponse) }
    if cbProperties.contains(.notify) { flags.insert(.notify) }
    if cbProperties.contains(.indicate) { flags.insert(.indicate) }
    self = flags
  }
}

struct BleCharacteristicDescriptor: Sendable {
  let uuid: CBUUID
  let flags: BleCharacteristicFlags
}

struct BleServiceDescriptor: Sendable {
  let uuid: CBUUID
  let characteristics: [BleCharacteristicDescriptor]
}

struct BleSelectedCharacteristic: Equatable, Sendable {
  let serviceUuid: CBUUID
  let characteristicUuid: CBUUID
  let prefersWithoutResponse: Bool
}

/// Pure, deterministic GATT service & characteristic selector with 3-tier resolution:
/// 1. Explicit consumer UUID overrides (`serviceUuid` / `writeCharacteristicUuid`)
/// 2. Well-known thermal printer GATT UUIDs in preference order
/// 3. Universal fallback across ALL non-system services (any vendor/custom printer UUID works!)
enum BleGattSelector {
  static func selectWriteCharacteristic(
    services: [BleServiceDescriptor],
    explicitService: CBUUID?,
    explicitChar: CBUUID?
  ) -> BleSelectedCharacteristic? {
    if let explicitService {
      guard let svc = services.first(where: { $0.uuid == explicitService }) else {
        return nil
      }
      if let explicitChar {
        guard let ch = svc.characteristics.first(where: {
          $0.uuid == explicitChar && $0.flags.isWritable
        }) else {
          return nil
        }
        return makeSelection(serviceUuid: svc.uuid, char: ch)
      }
      guard let preferred = findPreferredWritable(in: svc.characteristics) else {
        return nil
      }
      return makeSelection(serviceUuid: svc.uuid, char: preferred)
    }

    if let explicitChar {
      for svc in services {
        if let ch = svc.characteristics.first(where: {
          $0.uuid == explicitChar && $0.flags.isWritable
        }) {
          return makeSelection(serviceUuid: svc.uuid, char: ch)
        }
      }
      return nil
    }

    // Tier 2: Well-known thermal printer services in preference order.
    for knownServiceUuid in BleGattUuids.knownServiceUuids {
      guard let svc = services.first(where: { $0.uuid == knownServiceUuid }) else {
        continue
      }
      if let match = findPreferredWritable(in: svc.characteristics) {
        return makeSelection(serviceUuid: svc.uuid, char: match)
      }
    }

    // Tier 3: Universal fallback across ALL non-system services (any custom/vendor UUID).
    var fallbackWithResponse: BleSelectedCharacteristic?
    for svc in services {
      if BleGattUuids.excludedSystemServices.contains(svc.uuid) {
        continue
      }
      for ch in svc.characteristics {
        if ch.flags.contains(.writeWithoutResponse) {
          return makeSelection(serviceUuid: svc.uuid, char: ch)
        }
        if fallbackWithResponse == nil && ch.flags.contains(.write) {
          fallbackWithResponse = makeSelection(serviceUuid: svc.uuid, char: ch)
        }
      }
    }
    return fallbackWithResponse
  }

  static func selectNotifyCharacteristic(
    services: [BleServiceDescriptor],
    activeServiceUuid: CBUUID,
    explicitNotify: CBUUID?
  ) -> (serviceUuid: CBUUID, characteristicUuid: CBUUID)? {
    if let explicitNotify {
      for svc in services {
        if let ch = svc.characteristics.first(where: {
          $0.uuid == explicitNotify && $0.flags.isNotifiable
        }) {
          return (svc.uuid, ch.uuid)
        }
      }
      return nil
    }

    guard let activeSvc = services.first(where: { $0.uuid == activeServiceUuid }) else {
      return nil
    }
    guard let ch = activeSvc.characteristics.first(where: { $0.flags.isNotifiable }) else {
      return nil
    }
    return (activeSvc.uuid, ch.uuid)
  }

  private static func findPreferredWritable(
    in characteristics: [BleCharacteristicDescriptor]
  ) -> BleCharacteristicDescriptor? {
    for knownCharUuid in BleGattUuids.knownWriteCharacteristicUuids {
      if let ch = characteristics.first(where: {
        $0.uuid == knownCharUuid && $0.flags.isWritable
      }) {
        return ch
      }
    }
    return characteristics.first(where: { $0.flags.contains(.writeWithoutResponse) })
      ?? characteristics.first(where: { $0.flags.contains(.write) })
  }

  private static func makeSelection(
    serviceUuid: CBUUID,
    char: BleCharacteristicDescriptor
  ) -> BleSelectedCharacteristic {
    BleSelectedCharacteristic(
      serviceUuid: serviceUuid,
      characteristicUuid: char.uuid,
      prefersWithoutResponse: char.flags.contains(.writeWithoutResponse)
    )
  }
}

// MARK: - Stale Disconnect & Connect-Abort Trackers (Deterministic & Unit-Testable)

/// Tracks pending `cancelPeripheralConnection` acknowledgements per peripheral UUID.
///
/// Unlike a simple `Set<UUID>` cleared on waiter timeout, per-cancel expiry timestamps persist
/// across a 1.5 s `disconnectAndWait()` timer expiry so a late `didDisconnectPeripheral` from an
/// earlier cancel cannot fail a newly started `connect()` while still in `.connecting`. Once
/// `didConnect` succeeds for the new connection, any leftover allowance is cleared immediately,
/// and stale entries for peripherals that never reconnect expire automatically after `ttlNs`.
struct BleDisconnectTracker: Sendable {
  static let defaultTtlNs: UInt64 = 10_000_000_000 // 10 s
  static let maxTrackedPeripherals = 64

  private let ttlNs: UInt64
  private var pendingExpiries: [UUID: [UInt64]] = [:]

  init(ttlNs: UInt64 = BleDisconnectTracker.defaultTtlNs) {
    self.ttlNs = ttlNs
  }

  var trackedPeripheralCount: Int {
    pendingExpiries.count
  }

  mutating func recordCancel(
    for peripheralId: UUID,
    nowNs: UInt64 = DispatchTime.now().uptimeNanoseconds
  ) {
    pruneExpired(nowNs: nowNs)
    let expiry = nowNs &+ ttlNs
    pendingExpiries[peripheralId, default: []].append(expiry)

    // Defensive cap so long-running POS apps never grow unbounded even under rapid churn.
    if pendingExpiries.count > Self.maxTrackedPeripherals,
       let oldest = pendingExpiries.min(by: { ($0.value.last ?? 0) < ($1.value.last ?? 0) })?.key
    {
      pendingExpiries.removeValue(forKey: oldest)
    }
  }

  mutating func recordDidConnect(for peripheralId: UUID) {
    pendingExpiries.removeValue(forKey: peripheralId)
  }

  /// Extends any currently live cancel allowance for `peripheralId` to at least `minRemainingNs`
  /// when a fresh `connect()` begins (so a long `timeoutMs` up to 120 s remains protected against
  /// a late `didDisconnectPeripheral` from a prior cancel, without resurrecting expired entries).
  mutating func extendAllowance(
    for peripheralId: UUID,
    minRemainingNs: UInt64,
    nowNs: UInt64 = DispatchTime.now().uptimeNanoseconds
  ) {
    pruneExpired(nowNs: nowNs)
    guard let existing = pendingExpiries[peripheralId], !existing.isEmpty else { return }
    let minExpiry = nowNs &+ minRemainingNs
    pendingExpiries[peripheralId] = existing.map { max($0, minExpiry) }
  }

  mutating func reset() {
    pendingExpiries.removeAll()
  }

  mutating func shouldConsumeDidDisconnect(
    for peripheralId: UUID,
    hasActiveWaiter: Bool,
    isConnectingActivePeripheral: Bool,
    hasActivePeripheral: Bool,
    nowNs: UInt64 = DispatchTime.now().uptimeNanoseconds
  ) -> Bool {
    pruneExpired(nowNs: nowNs)
    if hasActiveWaiter {
      consumeOne(for: peripheralId)
      return true
    }
    guard !(pendingExpiries[peripheralId]?.isEmpty ?? true) else {
      return false
    }
    // Consume late disconnect from a prior timed-out cancel while idle or while a fresh
    // `connect()` is still in `.connecting` (before `didConnect` has fired).
    if !hasActivePeripheral || isConnectingActivePeripheral {
      consumeOne(for: peripheralId)
      return true
    }
    return false
  }

  mutating func shouldConsumeDidFailToConnect(
    for peripheralId: UUID,
    hasActiveWaiter: Bool,
    isConnectingActivePeripheral: Bool,
    nowNs: UInt64 = DispatchTime.now().uptimeNanoseconds
  ) -> Bool {
    pruneExpired(nowNs: nowNs)
    // Only treat `didFailToConnect` as a cancel acknowledgement when we are actively awaiting
    // disconnect or idle (never swallow a genuine failure of a fresh `connect()` attempt).
    if hasActiveWaiter {
      consumeOne(for: peripheralId)
      return true
    }
    if !isConnectingActivePeripheral, !(pendingExpiries[peripheralId]?.isEmpty ?? true) {
      consumeOne(for: peripheralId)
      return true
    }
    return false
  }

  private mutating func pruneExpired(nowNs: UInt64) {
    for (id, expiries) in pendingExpiries {
      let live = expiries.filter { $0 > nowNs }
      if live.isEmpty {
        pendingExpiries.removeValue(forKey: id)
      } else if live.count != expiries.count {
        pendingExpiries[id] = live
      }
    }
  }

  private mutating func consumeOne(for peripheralId: UUID) {
    guard var list = pendingExpiries[peripheralId], !list.isEmpty else { return }
    list.removeFirst()
    if list.isEmpty {
      pendingExpiries.removeValue(forKey: peripheralId)
    } else {
      pendingExpiries[peripheralId] = list
    }
  }
}

/// Thread-safe monotonic disconnect-epoch controller preventing an in-flight `connect()` or
/// `autoRetry` backoff sleep from outliving an explicit `disconnect()` or `dispose()` call.
final class BleConnectAbortController: @unchecked Sendable {
  private let lock = BleLock()
  private var epoch: UInt64 = 0
  private var activeSleepContinuation: CheckedContinuation<Bool, Never>?
  private var activeSleepTimer: DispatchSourceTimer?

  func captureEpoch() -> UInt64 {
    lock.withLock { epoch }
  }

  func isAborted(since startEpoch: UInt64) -> Bool {
    lock.withLock { epoch != startEpoch }
  }

  func signalDisconnect() {
    let contToResume: CheckedContinuation<Bool, Never>? = lock.withLock {
      epoch &+= 1
      activeSleepTimer?.cancel()
      activeSleepTimer = nil
      let cont = activeSleepContinuation
      activeSleepContinuation = nil
      return cont
    }
    contToResume?.resume(returning: false)
  }

  /// Sleeps for `delayMs` on `queue`, returning `true` if the sleep completed without an
  /// intervening `signalDisconnect()`, or `false` immediately if aborted.
  func sleepForRetry(delayMs: Int, on queue: DispatchQueue, since startEpoch: UInt64) async -> Bool {
    await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
      let alreadyAborted: Bool = lock.withLock {
        if epoch != startEpoch {
          return true
        }
        // Cancel any stray previous sleeper defensively.
        activeSleepTimer?.cancel()
        let prev = activeSleepContinuation
        activeSleepContinuation = continuation
        let timer = BleTimer.makeOneShot(on: queue, delayMs: delayMs) { [weak self] in
          guard let self else { return }
          let (cont, ok): (CheckedContinuation<Bool, Never>?, Bool) = self.lock.withLock {
            self.activeSleepTimer?.cancel()
            self.activeSleepTimer = nil
            let c = self.activeSleepContinuation
            self.activeSleepContinuation = nil
            return (c, self.epoch == startEpoch)
          }
          cont?.resume(returning: ok)
        }
        activeSleepTimer = timer
        if let prev {
          queue.async { prev.resume(returning: false) }
        }
        return false
      }
      if alreadyAborted {
        continuation.resume(returning: false)
      }
    }
  }
}
