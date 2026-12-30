import CoreBluetooth
import Foundation
import NitroModules
import XCTest
@testable import ViokuReactNativeEscpos

// MARK: - Mock BleSessionTransport for Deterministic Backpressure & Coalescing Tests

private final class MockBleTransport: BleSessionTransport, @unchecked Sendable {
  var canSendWriteWithoutResponse: Bool = true
  var maxWritePayloadLength: Int = 20
  var prefersWriteWithoutResponse: Bool = true

  var writtenChunks: [Data] = []
  var cancelled = false
  var onWriteChunk: ((Data, Bool) -> Void)?

  func writeChunk(_ data: Data, withoutResponse: Bool) {
    writtenChunks.append(data)
    onWriteChunk?(data, withoutResponse)
  }

  func cancelTransport() {
    cancelled = true
  }

  var allWrittenBytes: Data {
    writtenChunks.reduce(into: Data()) { $0.append($1) }
  }
}

private func awaitBlePromise<T>(_ promise: Promise<T>, timeout: TimeInterval = 5.0) throws -> T {
  let sem = DispatchSemaphore(value: 0)
  var outcome: Result<T, Error>?
  promise
    .then { value in
      outcome = .success(value)
      sem.signal()
    }
    .catch { error in
      outcome = .failure(error)
      sem.signal()
    }

  let waitResult = sem.wait(timeout: .now() + timeout)
  guard waitResult == .success, let resolved = outcome else {
    throw NSError(domain: "BleManagerTests", code: 999, userInfo: [
      NSLocalizedDescriptionKey: "Promise timed out after \(timeout)s"
    ])
  }
  return try resolved.get()
}

// MARK: - BleManager Native XCTest Suite

final class BleManagerTests: XCTestCase {

  // MARK: - UUID & Config Validation

  func testUuidValidationNeverCrashesAndHandles16Bit32Bit128Bit() throws {
    let short16 = try BleValidation.parseCbuuid("18F0", fieldName: "serviceUuid")
    let full128 = try BleValidation.parseCbuuid(
      "000018F0-0000-1000-8000-00805F9B34FB",
      fieldName: "serviceUuid"
    )
    let mid32 = try BleValidation.parseCbuuid("000018F0", fieldName: "serviceUuid")
    XCTAssertEqual(short16, full128, "CBUUID equality must match 16-bit and 128-bit standard base UUIDs")
    XCTAssertEqual(short16, mid32)

    let custom128 = try BleValidation.parseCbuuid(
      "12345678-1234-1234-1234-123456789abc",
      fieldName: "serviceUuid"
    )
    XCTAssertEqual(custom128.uuidString, "12345678-1234-1234-1234-123456789ABC")

    // Invalid UUID strings must throw BleError.invalidArgument cleanly (never crash ObjC CBUUID!)
    for bad in ["", "   ", "not-a-uuid", "ZZZZ", "12345", "18F0-BAD", "AA:BB:CC:DD:EE:FF"] {
      XCTAssertFalse(BleValidation.isValidBleUuidString(bad), "Expected invalid UUID: \(bad)")
      XCTAssertThrowsError(try BleValidation.parseCbuuid(bad, fieldName: "test"))
    }

    // Peripheral UUID parsing
    let validUuid = try BleValidation.parsePeripheralUuid("550e8400-e29b-41d4-a716-446655440000")
    XCTAssertEqual(validUuid.uuidString, "550E8400-E29B-41D4-A716-446655440000")
    XCTAssertThrowsError(try BleValidation.parsePeripheralUuid("AA:BB:CC:DD:EE:FF"))
    XCTAssertThrowsError(try BleValidation.parsePeripheralUuid("   "))
  }

  func testConfigValidationOverflowClampingAndRssiSanitization() throws {
    // Huge finite Doubles clamp cleanly without Swift Int traps
    let scanCfg = try BleScanConfig(timeoutMs: 1e30, rawServiceUuids: ["18F0", "  ", "FFF0"])
    XCTAssertEqual(scanCfg.timeoutMs, BleConstants.maxScanTimeoutMs)
    XCTAssertEqual(scanCfg.serviceUuids.count, 2)

    let connectCfg = try BleConnectConfig(
      timeoutMs: 0,
      serviceUuid: "",
      writeCharacteristicUuid: "",
      notifyCharacteristicUuid: "",
      mtu: 512,
      autoRetry: true
    )
    XCTAssertEqual(connectCfg.timeoutMs, BleConstants.defaultTimeoutMs)
    XCTAssertEqual(connectCfg.mtu, 512)

    // Invalid MTU (< 23 and != 0) or fractional values throw INVALID_ARGUMENT
    XCTAssertThrowsError(
      try BleConnectConfig(
        timeoutMs: 5_000,
        serviceUuid: "",
        writeCharacteristicUuid: "",
        notifyCharacteristicUuid: "",
        mtu: 10,
        autoRetry: true
      )
    )
    XCTAssertThrowsError(try BleWriteConfig(chunkSize: 12.5, delayMs: 0))
    XCTAssertThrowsError(try BleWriteConfig(chunkSize: -1, delayMs: 0))
    XCTAssertThrowsError(try BleWriteConfig(chunkSize: 0, delayMs: .nan))

    // RSSI sentinel 127 sanitizes to 0
    XCTAssertEqual(BleValidation.sanitizeRssi(127), 0)
    XCTAssertEqual(BleValidation.sanitizeRssi(-58), -58)

    // Effective max payload respects OS limit and consumer MTU cap
    XCTAssertEqual(BleValidation.effectiveMaxPayload(osMaxWriteLength: 182, requestedMtu: 512), 182)
    XCTAssertEqual(BleValidation.effectiveMaxPayload(osMaxWriteLength: 512, requestedMtu: 100), 97)
    XCTAssertEqual(BleValidation.effectiveMaxPayload(osMaxWriteLength: 182, requestedMtu: 0), 182)
    XCTAssertEqual(BleValidation.effectiveMaxPayload(osMaxWriteLength: 12, requestedMtu: 0), 20)
  }

  // MARK: - 3-Tier GATT Service / Characteristic Selector

  func testGattSelectorThreeTierResolutionIncludingArbitraryCustomUuids() throws {
    let sysAccess = BleServiceDescriptor(
      uuid: CBUUID(string: "1800"),
      characteristics: [
        BleCharacteristicDescriptor(uuid: CBUUID(string: "2A00"), flags: [.write]),
      ]
    )
    let batterySvc = BleServiceDescriptor(
      uuid: CBUUID(string: "180F"),
      characteristics: [
        BleCharacteristicDescriptor(uuid: CBUUID(string: "2A19"), flags: [.notify, .write]),
      ]
    )
    let otaSvc = BleServiceDescriptor(
      uuid: CBUUID(string: "FE59"),
      characteristics: [
        BleCharacteristicDescriptor(uuid: CBUUID(string: "FE5A"), flags: [.writeWithoutResponse]),
      ]
    )
    let printerSvc = BleServiceDescriptor(
      uuid: CBUUID(string: "000018F0-0000-1000-8000-00805F9B34FB"),
      characteristics: [
        BleCharacteristicDescriptor(uuid: CBUUID(string: "2AF0"), flags: [.notify]),
        BleCharacteristicDescriptor(
          uuid: CBUUID(string: "2AF1"),
          flags: [.write, .writeWithoutResponse]
        ),
      ]
    )

    // Tier 2: Known thermal printer service beats earlier OTA & system services
    let selectedKnown = BleGattSelector.selectWriteCharacteristic(
      services: [sysAccess, batterySvc, otaSvc, printerSvc],
      explicitService: nil,
      explicitChar: nil
    )
    XCTAssertEqual(selectedKnown?.serviceUuid, CBUUID(string: "18F0"))
    XCTAssertEqual(selectedKnown?.characteristicUuid, CBUUID(string: "2AF1"))
    XCTAssertEqual(selectedKnown?.prefersWithoutResponse, true)

    let notifyKnown = BleGattSelector.selectNotifyCharacteristic(
      services: [sysAccess, batterySvc, otaSvc, printerSvc],
      activeServiceUuid: CBUUID(string: "18F0"),
      explicitNotify: nil
    )
    XCTAssertEqual(notifyKnown?.characteristicUuid, CBUUID(string: "2AF0"))

    // Tier 1: Explicit override selects non-printer UUID cleanly
    let selectedOverride = BleGattSelector.selectWriteCharacteristic(
      services: [sysAccess, otaSvc, printerSvc],
      explicitService: CBUUID(string: "FE59"),
      explicitChar: CBUUID(string: "FE5A")
    )
    XCTAssertEqual(selectedOverride?.serviceUuid, CBUUID(string: "FE59"))
    XCTAssertEqual(selectedOverride?.characteristicUuid, CBUUID(string: "FE5A"))

    // Tier 3: Universal fallback works for ANY unknown custom vendor UUID (not limited!)
    let customSvcUuid = CBUUID(string: "12345678-1234-1234-1234-123456789ABC")
    let customWriteUuid = CBUUID(string: "12345678-1234-1234-1234-123456789ABD")
    let customNotifyUuid = CBUUID(string: "12345678-1234-1234-1234-123456789ABE")
    let customSvc = BleServiceDescriptor(
      uuid: customSvcUuid,
      characteristics: [
        BleCharacteristicDescriptor(uuid: customNotifyUuid, flags: [.indicate]),
        BleCharacteristicDescriptor(uuid: customWriteUuid, flags: [.write]),
      ]
    )
    let selectedCustom = BleGattSelector.selectWriteCharacteristic(
      services: [sysAccess, batterySvc, customSvc],
      explicitService: nil,
      explicitChar: nil
    )
    XCTAssertEqual(selectedCustom?.serviceUuid, customSvcUuid)
    XCTAssertEqual(selectedCustom?.characteristicUuid, customWriteUuid)
    XCTAssertEqual(selectedCustom?.prefersWithoutResponse, false)

    let notifyCustom = BleGattSelector.selectNotifyCharacteristic(
      services: [sysAccess, batterySvc, customSvc],
      activeServiceUuid: customSvcUuid,
      explicitNotify: nil
    )
    XCTAssertEqual(notifyCustom?.characteristicUuid, customNotifyUuid)
  }

  // MARK: - Write Backpressure, Pacing, & Watchdog Tests

  func testWriteWithoutResponseBackpressureAndChunkOrder() throws {
    let queue = DispatchQueue(label: "com.vioku.escpos.tests.ble.backpressure")
    let transport = MockBleTransport()
    transport.maxWritePayloadLength = 20
    transport.prefersWriteWithoutResponse = true

    var stalledDisconnected = false
    let session = BleDataSession(queue: queue, chunkTimeoutMs: 2_000) {
      stalledDisconnected = true
    }
    queue.sync { session.activateOnQueue(transport: transport) }

    // Simulate CoreBluetooth backpressure: after every 2nd chunk, `canSendWriteWithoutResponse`
    // flips false until `peripheralIsReady` wakes the session 8 ms later.
    transport.onWriteChunk = { _, _ in
      if transport.writtenChunks.count % 2 == 0 {
        transport.canSendWriteWithoutResponse = false
        queue.asyncAfter(deadline: .now() + .milliseconds(8)) {
          transport.canSendWriteWithoutResponse = true
          session.handleIsReadyToSendWriteWithoutResponseOnQueue()
        }
      }
    }

    let payload = Data((0..<105).map { UInt8($0 & 0xFF) })
    let config = try BleWriteConfig(chunkSize: 0, delayMs: 2)

    let sem = DispatchSemaphore(value: 0)
    var writeResult: Result<Int, Error>?
    Task {
      do {
        let count = try await session.write(data: payload, config: config)
        writeResult = .success(count)
      } catch {
        writeResult = .failure(error)
      }
      sem.signal()
    }

    XCTAssertEqual(sem.wait(timeout: .now() + 5.0), .success)
    XCTAssertEqual(try writeResult?.get(), 105)
    XCTAssertFalse(stalledDisconnected)

    queue.sync {
      XCTAssertEqual(transport.writtenChunks.map(\.count), [20, 20, 20, 20, 20, 5])
      XCTAssertEqual(transport.allWrittenBytes, payload)
    }
  }

  func testWriteWithResponseSerializationAndWatchdogFailFast() throws {
    let queue = DispatchQueue(label: "com.vioku.escpos.tests.ble.withresponse")
    let transport = MockBleTransport()
    transport.maxWritePayloadLength = 32
    transport.prefersWriteWithoutResponse = false

    let session = BleDataSession(queue: queue, chunkTimeoutMs: 1_500) {}
    queue.sync { session.activateOnQueue(transport: transport) }

    transport.onWriteChunk = { _, withoutResponse in
      XCTAssertFalse(withoutResponse)
      queue.asyncAfter(deadline: .now() + .milliseconds(2)) {
        session.handleDidWriteValueOnQueue(error: nil)
      }
    }

    let payload = Data(repeating: 0x5A, count: 70)
    let config = try BleWriteConfig(chunkSize: 30, delayMs: 0)

    let sem = DispatchSemaphore(value: 0)
    var writtenCount: Int?
    Task {
      writtenCount = try? await session.write(data: payload, config: config)
      sem.signal()
    }
    XCTAssertEqual(sem.wait(timeout: .now() + 5.0), .success)
    XCTAssertEqual(writtenCount, 70)
    queue.sync {
      XCTAssertEqual(transport.writtenChunks.map(\.count), [30, 30, 10])
    }

    // Watchdog stall test: `canSendWriteWithoutResponse` stays false -> fail-fast + disconnect
    let stallTransport = MockBleTransport()
    stallTransport.prefersWriteWithoutResponse = true
    stallTransport.canSendWriteWithoutResponse = false

    let stallDisconnectExp = expectation(description: "stalled write triggers fail-fast disconnect")
    let stallSession = BleDataSession(queue: queue, chunkTimeoutMs: 80) {
      stallDisconnectExp.fulfill()
    }
    queue.sync { stallSession.activateOnQueue(transport: stallTransport) }

    let errSem = DispatchSemaphore(value: 0)
    var caughtError: Error?
    Task {
      do {
        _ = try await stallSession.write(data: Data([0x1B, 0x40]), config: config)
      } catch {
        caughtError = error
      }
      errSem.signal()
    }

    XCTAssertEqual(errSem.wait(timeout: .now() + 3.0), .success)
    wait(for: [stallDisconnectExp], timeout: 3.0)
    XCTAssertTrue(
      (caughtError as? BleError)?.code == "WRITE_FAILED",
      "Expected WRITE_FAILED on watchdog timeout, got: \(String(describing: caughtError))"
    )
  }

  // MARK: - Two-Way Read Coalescing & Disconnect Semantics

  func testReadCoalescingTimeoutAndDisconnect() throws {
    let queue = DispatchQueue(label: "com.vioku.escpos.tests.ble.read")
    let transport = MockBleTransport()
    let session = BleDataSession(queue: queue) {}
    queue.sync { session.activateOnQueue(transport: transport) }

    // 1. Timeout with 0 bytes returns empty Data
    let emptySem = DispatchSemaphore(value: 0)
    var emptyData: Data?
    Task {
      emptyData = try? await session.read(timeoutMs: 50)
      emptySem.signal()
    }
    XCTAssertEqual(emptySem.wait(timeout: .now() + 2.0), .success)
    XCTAssertEqual(emptyData, Data())

    // 2. Multi-notification coalescing within 20 ms
    let coalSem = DispatchSemaphore(value: 0)
    var coalesced: Data?
    Task {
      coalesced = try? await session.read(timeoutMs: 500)
      coalSem.signal()
    }
    queue.asyncAfter(deadline: .now() + .milliseconds(10)) {
      session.handleIncomingNotificationOnQueue(Data([0x12, 0x00]))
    }
    queue.asyncAfter(deadline: .now() + .milliseconds(16)) {
      session.handleIncomingNotificationOnQueue(Data([0x04, 0x08]))
    }
    XCTAssertEqual(coalSem.wait(timeout: .now() + 2.0), .success)
    XCTAssertEqual(coalesced, Data([0x12, 0x00, 0x04, 0x08]))

    // 3. Deactivate fails subsequent reads with DISCONNECTED
    queue.sync {
      session.deactivateOnQueue(error: .disconnected("Printer disconnected"))
    }
    let discSem = DispatchSemaphore(value: 0)
    var discErr: Error?
    Task {
      do {
        _ = try await session.read(timeoutMs: 200)
      } catch {
        discErr = error
      }
      discSem.signal()
    }
    XCTAssertEqual(discSem.wait(timeout: .now() + 2.0), .success)
    XCTAssertEqual((discErr as? BleError)?.code, "DISCONNECTED")
  }

  // MARK: - Permission Guards & Nitro BleManager Simulator Contract

  func testPermissionHelpersAndNitroBleManagerSimulatorSafety() throws {
    XCTAssertTrue(BlePermissionHelpers.hasBluetoothUsageDescription(value: "Print receipts"))
    XCTAssertFalse(BlePermissionHelpers.hasBluetoothUsageDescription(value: "   "))
    XCTAssertFalse(BlePermissionHelpers.hasBluetoothUsageDescription(value: nil))

    // Never apply a short 5s timeout while iOS is presenting the first-time Bluetooth prompt
    XCTAssertFalse(
      BlePermissionHelpers.shouldUseShortCentralReadyTimeout(
        allowPrompt: true,
        isNotDetermined: true
      )
    )
    XCTAssertTrue(
      BlePermissionHelpers.shouldUseShortCentralReadyTimeout(
        allowPrompt: true,
        isNotDetermined: false
      )
    )
    XCTAssertTrue(
      BlePermissionHelpers.shouldUseShortCentralReadyTimeout(
        allowPrompt: false,
        isNotDetermined: false
      )
    )

    // Cross-service notify characteristic selection works even when serviceUuid differs
    let writeSvc = BleServiceDescriptor(
      uuid: CBUUID(string: "FFF0"),
      characteristics: [
        BleCharacteristicDescriptor(uuid: CBUUID(string: "FFF2"), flags: [.writeWithoutResponse]),
      ]
    )
    let notifySvc = BleServiceDescriptor(
      uuid: CBUUID(string: "FFF1"),
      characteristics: [
        BleCharacteristicDescriptor(uuid: CBUUID(string: "FFF4"), flags: [.notify]),
      ]
    )
    let crossNotify = BleGattSelector.selectNotifyCharacteristic(
      services: [writeSvc, notifySvc],
      activeServiceUuid: CBUUID(string: "FFF0"),
      explicitNotify: CBUUID(string: "FFF4")
    )
    XCTAssertEqual(crossNotify?.serviceUuid, CBUUID(string: "FFF1"))
    XCTAssertEqual(crossNotify?.characteristicUuid, CBUUID(string: "FFF4"))

    let manager = BleManager()
    defer { manager.dispose() }

    XCTAssertEqual(try manager.getNegotiatedMtu(), Double(BleConstants.defaultMtu))
    let connected = try awaitBlePromise(try manager.getConnectedDevice())
    if case .first = connected {
      // Expected null when disconnected
    } else {
      XCTFail("Expected null connected device initially")
    }

    #if targetEnvironment(simulator)
    XCTAssertFalse(try manager.isSupported())
    XCTAssertFalse(try manager.hasPermissions())
    XCTAssertFalse(try awaitBlePromise(try manager.isEnabled()))
    XCTAssertFalse(try awaitBlePromise(try manager.requestPermissions()))
    XCTAssertThrowsError(
      try awaitBlePromise(
        try manager.startScan(options: NativeBleScanOptions(timeoutMs: 1_000, serviceUuids: []))
      )
    ) { error in
      XCTAssertTrue(
        error.localizedDescription.contains("[ESCPOS_ERR:BLUETOOTH_UNSUPPORTED]"),
        "Expected BLUETOOTH_UNSUPPORTED on Simulator, got: \(error.localizedDescription)"
      )
    }
    #endif
  }

  // MARK: - Stale Disconnect Tracker, Abortable Retry, & Bounded Coalesce Cap

  func testStaleDidDisconnectAfterWaiterTimeoutNeverKillsFreshConnect() {
    let peripheralId = UUID()
    var tracker = BleDisconnectTracker()

    // 1. Normal cancel with active waiter -> consumed
    tracker.recordCancel(for: peripheralId)
    XCTAssertTrue(
      tracker.shouldConsumeDidDisconnect(
        for: peripheralId,
        hasActiveWaiter: true,
        isConnectingActivePeripheral: false,
        hasActivePeripheral: false
      )
    )
    // Subsequent genuine disconnect on live connection -> NOT consumed
    XCTAssertFalse(
      tracker.shouldConsumeDidDisconnect(
        for: peripheralId,
        hasActiveWaiter: false,
        isConnectingActivePeripheral: false,
        hasActivePeripheral: true
      )
    )

    // 2. Waiter timed out at 1.5 s (hasActiveWaiter == false), fresh connect() starts
    // (.connecting), then late didDisconnect arrives -> MUST be consumed so new connect lives!
    tracker.recordCancel(for: peripheralId)
    XCTAssertTrue(
      tracker.shouldConsumeDidDisconnect(
        for: peripheralId,
        hasActiveWaiter: false,
        isConnectingActivePeripheral: true,
        hasActivePeripheral: true
      )
    )

    // 3. Genuine didFailToConnect during fresh connect() after timed-out cancel -> NOT swallowed!
    tracker.recordCancel(for: peripheralId)
    XCTAssertFalse(
      tracker.shouldConsumeDidFailToConnect(
        for: peripheralId,
        hasActiveWaiter: false,
        isConnectingActivePeripheral: true
      )
    )

    // 4. Fresh connect succeeds (didConnect) -> clears leftover allowance so real disconnect fires
    tracker.recordDidConnect(for: peripheralId)
    XCTAssertFalse(
      tracker.shouldConsumeDidDisconnect(
        for: peripheralId,
        hasActiveWaiter: false,
        isConnectingActivePeripheral: false,
        hasActivePeripheral: true
      )
    )

    // 5. Abandoned cancel allowances expire automatically after TTL (no unbounded growth)
    var expiringTracker = BleDisconnectTracker(ttlNs: 1_000)
    let abandonedId = UUID()
    expiringTracker.recordCancel(for: abandonedId, nowNs: 5_000)
    XCTAssertEqual(expiringTracker.trackedPeripheralCount, 1)
    // After TTL (nowNs = 6_500 > 6_000), entry is pruned and does NOT swallow a disconnect
    XCTAssertFalse(
      expiringTracker.shouldConsumeDidDisconnect(
        for: abandonedId,
        hasActiveWaiter: false,
        isConnectingActivePeripheral: true,
        hasActivePeripheral: true,
        nowNs: 6_500
      )
    )
    XCTAssertEqual(expiringTracker.trackedPeripheralCount, 0)

    // 6. Extending a live allowance on fresh connect() protects long connect timeouts (> default TTL)
    //    without resurrecting already-expired entries
    var longConnectTracker = BleDisconnectTracker(ttlNs: 10_000)
    let longId = UUID()
    longConnectTracker.recordCancel(for: longId, nowNs: 1_000)
    longConnectTracker.extendAllowance(for: longId, minRemainingNs: 120_000, nowNs: 3_000)
    // Still live at t = 60_000 (past original 11_000 TTL, inside extended 123_000 window)
    XCTAssertTrue(
      longConnectTracker.shouldConsumeDidDisconnect(
        for: longId,
        hasActiveWaiter: false,
        isConnectingActivePeripheral: true,
        hasActivePeripheral: true,
        nowNs: 60_000
      )
    )
    // Already-expired entry is never resurrected by extendAllowance
    let expiredId = UUID()
    longConnectTracker.recordCancel(for: expiredId, nowNs: 1_000)
    longConnectTracker.extendAllowance(for: expiredId, minRemainingNs: 120_000, nowNs: 20_000)
    XCTAssertEqual(longConnectTracker.trackedPeripheralCount, 0)
  }

  func testDisconnectSignalImmediatelyAbortsInFlightRetryBackoff() {
    let queue = DispatchQueue(label: "com.vioku.escpos.tests.ble.abort")
    let controller = BleConnectAbortController()
    let startEpoch = controller.captureEpoch()
    XCTAssertFalse(controller.isAborted(since: startEpoch))

    let sem = DispatchSemaphore(value: 0)
    var sleepResult: Bool?
    let startedAt = DispatchTime.now()
    Task {
      sleepResult = await controller.sleepForRetry(delayMs: 2_000, on: queue, since: startEpoch)
      sem.signal()
    }

    // Signal disconnect 20 ms into a 2,000 ms retry backoff -> must wake immediately with false
    queue.asyncAfter(deadline: .now() + .milliseconds(20)) {
      controller.signalDisconnect()
    }

    XCTAssertEqual(sem.wait(timeout: .now() + 1.0), .success)
    let elapsedMs =
      Int((DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds) / 1_000_000)
    XCTAssertEqual(sleepResult, false)
    XCTAssertTrue(controller.isAborted(since: startEpoch))
    XCTAssertLessThan(elapsedMs, 500, "Retry sleep must abort immediately on disconnect()")
  }

  func testReadCoalesceSessionEnforcesMaxBufferCapDuringActiveCoalesce() throws {
    let queue = DispatchQueue(label: "com.vioku.escpos.tests.read.cap")
    let capBytes = 1_024
    let session = ReadCoalesceSession(
      queue: queue,
      defaultTimeoutMs: 500,
      coalesceMs: 50,
      maxCoalesceTotalMs: 500,
      maxBufferBytes: capBytes,
      maxBufferPackets: nil
    ) {
      BleError.disconnected("disconnected")
    }
    queue.sync { session.activateOnQueue() }

    let sem = DispatchSemaphore(value: 0)
    var firstRead: Data?
    Task {
      firstRead = try? await session.read(timeoutMs: 500)
      sem.signal()
    }

    // Flood 3 * 512 = 1,536 bytes rapidly during a single coalesce window -> first read caps at 1,024 B
    queue.asyncAfter(deadline: .now() + .milliseconds(5)) {
      session.handleIncomingBytesOnQueue(Data(repeating: 0x11, count: 512))
      session.handleIncomingBytesOnQueue(Data(repeating: 0x22, count: 512))
      session.handleIncomingBytesOnQueue(Data(repeating: 0x33, count: 512))
    }

    XCTAssertEqual(sem.wait(timeout: .now() + 2.0), .success)
    XCTAssertEqual(firstRead?.count, capBytes)

    // Overflow tail (512 bytes of 0x33) remains cleanly readable in the next read()
    let sem2 = DispatchSemaphore(value: 0)
    var secondRead: Data?
    Task {
      secondRead = try? await session.read(timeoutMs: 200)
      sem2.signal()
    }
    XCTAssertEqual(sem2.wait(timeout: .now() + 2.0), .success)
    XCTAssertEqual(secondRead, Data(repeating: 0x33, count: 512))
  }

  // MARK: - Deinit Safety (JS Reload / Hermes GC Without Explicit dispose())

  func testBleManagerDeinitWithoutDisposeDoesNotResurrectOrCrash() throws {
    // Reproduces React Native Fast Refresh / Hermes GC finalizing `BleManager` directly via
    // `deinit` without calling `dispose()` first. Previously `cleanup()` captured `[self]`
    // in `queue.async`, causing Swift object resurrection / `EXC_BAD_ACCESS`.
    for _ in 0..<25 {
      try autoreleasepool {
        let manager = BleManager()
        let unsubFound = try manager.onDeviceFound { _ in }
        let unsubState = try manager.onBluetoothStateChanged { _ in }
        let unsubDisc = try manager.onDisconnected { _ in }
        _ = try manager.isSupported()
        _ = try manager.getNegotiatedMtu()
        _ = try awaitBlePromise(try manager.getConnectedDevice())
        unsubFound()
        unsubState()
        unsubDisc()
        // Intentionally do NOT call `manager.dispose()` — let `deinit` run cleanup directly.
      }
    }

    // Also verify `dispose()` followed by `deinit` stays idempotent.
    autoreleasepool {
      let manager = BleManager()
      manager.dispose()
      manager.dispose()
    }

    // Verify `BleCentralState.shutdown(on:)` cleanly resumes pending stateWaiters without leaks.
    let queue = DispatchQueue(label: "com.vioku.escpos.tests.ble.centralstate")
    let state = BleCentralState()
    let sem = DispatchSemaphore(value: 0)
    var observedState: CBManagerState?

    Task {
      let (_, resolvedState) = await withCheckedContinuation {
        (cont: CheckedContinuation<(CBCentralManager?, CBManagerState), Never>) in
        queue.async {
          let timer = BleTimer.makeOneShot(on: queue, delayMs: 5_000) {}
          state.stateWaiters.append((1, timer, cont))
          state.shutdown(on: queue)
        }
      }
      observedState = resolvedState
      sem.signal()
    }

    XCTAssertEqual(sem.wait(timeout: .now() + 2.0), .success)
    XCTAssertEqual(observedState, .unknown)
    queue.sync {
      XCTAssertTrue(state.stateWaiters.isEmpty)
      XCTAssertFalse(state.isScanning)
      XCTAssertNil(state.centralManager)
    }
  }
}
