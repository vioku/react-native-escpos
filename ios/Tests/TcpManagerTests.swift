import Darwin
import Foundation
import Network
import NitroModules
import XCTest
import dnssd
@testable import ViokuReactNativeEscpos

// MARK: - Deterministic Closed Loopback Port (Zero Teardown / Port-Reuse Flakes)

/// Reserves an ephemeral IPv4 loopback port via POSIX `bind()` WITHOUT calling `listen()`.
/// While open, no other socket can reuse the port and the kernel immediately rejects every
/// incoming TCP SYN with `RST` (`ECONNREFUSED`), eliminating `NWListener.cancel()` teardown races.
private final class ClosedLoopbackPort {
  private let fd: Int32
  let port: Int

  init() throws {
    let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard sock >= 0 else {
      throw NSError(domain: "ClosedLoopbackPort", code: Int(errno), userInfo: [
        NSLocalizedDescriptionKey: "socket() failed with errno \(errno)"
      ])
    }

    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = 0
    addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

    let bindResult = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        Darwin.bind(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bindResult == 0 else {
      let err = errno
      Darwin.close(sock)
      throw NSError(domain: "ClosedLoopbackPort", code: Int(err), userInfo: [
        NSLocalizedDescriptionKey: "bind() failed with errno \(err)"
      ])
    }

    var boundAddr = sockaddr_in()
    var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
    let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        Darwin.getsockname(sock, sockPtr, &addrLen)
      }
    }
    guard nameResult == 0 else {
      let err = errno
      Darwin.close(sock)
      throw NSError(domain: "ClosedLoopbackPort", code: Int(err), userInfo: [
        NSLocalizedDescriptionKey: "getsockname() failed with errno \(err)"
      ])
    }

    self.fd = sock
    self.port = Int(UInt16(bigEndian: boundAddr.sin_port))
  }

  deinit {
    Darwin.close(fd)
  }
}

// MARK: - Lightweight Local TCP Mock Server (NWListener)

private final class MockTcpPrinterServer: @unchecked Sendable {
  let listener: NWListener
  private(set) var port: Int = 0
  private let queue = DispatchQueue(label: "com.vioku.escpos.tests.mockserver")
  private let lock = TcpUnfairLock()
  private var clients: [NWConnection] = []
  private var receivedData = Data()
  private var sawEof = false

  private let cancelSem = DispatchSemaphore(value: 0)
  private var isStopped = false

  var onBytesReceived: ((NWConnection, Data) -> Void)?
  var onClientConnected: ((NWConnection) -> Void)?
  var onClientEof: (() -> Void)?

  init(requiredLocalEndpoint: NWEndpoint? = nil) throws {
    let params = NWParameters.tcp
    if let localEndpoint = requiredLocalEndpoint {
      params.requiredLocalEndpoint = localEndpoint
    }
    let nwListener = try NWListener(using: params, on: .any)
    self.listener = nwListener

    let readySem = DispatchSemaphore(value: 0)
    var startError: Error?
    nwListener.stateUpdateHandler = { [weak self] state in
      switch state {
      case .ready:
        readySem.signal()
      case .failed(let err):
        startError = err
        readySem.signal()
      case .cancelled:
        self?.cancelSem.signal()
      default:
        break
      }
    }

    var assignedPort = 0
    nwListener.newConnectionHandler = { [weak self] conn in
      self?.accept(conn)
    }

    nwListener.start(queue: queue)
    let waitResult = readySem.wait(timeout: .now() + 15.0)
    if waitResult == .timedOut {
      nwListener.cancel()
      throw NSError(domain: "MockTcpPrinterServer", code: 1, userInfo: [
        NSLocalizedDescriptionKey: "NWListener timed out waiting for .ready"
      ])
    }
    if let startError {
      nwListener.cancel()
      throw startError
    }
    guard let p = nwListener.port?.rawValue else {
      nwListener.cancel()
      throw NSError(domain: "MockTcpPrinterServer", code: 2, userInfo: [
        NSLocalizedDescriptionKey: "NWListener has no assigned port"
      ])
    }
    assignedPort = Int(p)
    self.port = assignedPort
  }

  deinit {
    stop()
  }

  func stop() {
    let shouldCancel = lock.withLock { () -> Bool in
      if isStopped { return false }
      isStopped = true
      return true
    }
    guard shouldCancel else { return }

    listener.newConnectionHandler = nil
    listener.cancel()
    _ = cancelSem.wait(timeout: .now() + 2.0)
    listener.stateUpdateHandler = nil

    let activeClients = lock.withLock { () -> [NWConnection] in
      let copy = clients
      clients.removeAll()
      return copy
    }
    for c in activeClients {
      c.cancel()
    }
  }

  func allReceivedBytes() -> Data {
    lock.withLock { receivedData }
  }

  func hasSeenEof() -> Bool {
    lock.withLock { sawEof }
  }

  func closeAllClients() {
    let activeClients = lock.withLock { () -> [NWConnection] in
      let copy = clients
      clients.removeAll()
      return copy
    }
    for conn in activeClients {
      conn.send(
        content: Data(),
        contentContext: .finalMessage,
        isComplete: true,
        completion: .contentProcessed { _ in
          conn.cancel()
        }
      )
    }
  }

  private func accept(_ conn: NWConnection) {
    lock.withLock { clients.append(conn) }
    conn.stateUpdateHandler = { [weak self] state in
      if case .ready = state {
        self?.onClientConnected?(conn)
      }
    }
    conn.start(queue: queue)
    receiveLoop(conn)
  }

  private func receiveLoop(_ conn: NWConnection) {
    conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
      guard let self else { return }
      if let data, !data.isEmpty {
        self.lock.withLock { self.receivedData.append(data) }
        self.onBytesReceived?(conn, data)
      }
      if isComplete {
        self.lock.withLock { self.sawEof = true }
        self.onClientEof?()
        conn.cancel()
        return
      }
      if error != nil {
        conn.cancel()
        return
      }
      self.receiveLoop(conn)
    }
  }
}

// MARK: - Promise Await Helper

private func awaitPromise<T>(_ promise: Promise<T>, timeout: TimeInterval = 5.0) throws -> T {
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
    throw NSError(domain: "TcpManagerTests", code: 999, userInfo: [
      NSLocalizedDescriptionKey: "Promise timed out after \(timeout)s"
    ])
  }
  return try resolved.get()
}

private func makeBuffer(_ bytes: [UInt8]) -> ArrayBuffer {
  let buffer = ArrayBuffer.allocate(size: bytes.count)
  if !bytes.isEmpty {
    bytes.withUnsafeBytes { raw in
      if let base = raw.baseAddress {
        memcpy(buffer.data, base, bytes.count)
      }
    }
  }
  return buffer
}

private func bytesFromBuffer(_ buffer: ArrayBuffer) -> [UInt8] {
  guard buffer.size > 0 else { return [] }
  return Array(UnsafeBufferPointer(start: buffer.data, count: buffer.size))
}

// MARK: - TcpManager Native XCTest Suite

final class TcpManagerTests: XCTestCase {

  // MARK: - Pure Unit Tests (Validation, Formatting, Configs)

  func testCanonicalAddressAndValidation() throws {
    let ipv4 = try TcpAddress.parse(host: " 192.168.1.50 ", rawPort: 9100)
    XCTAssertEqual(ipv4.host, "192.168.1.50")
    XCTAssertEqual(ipv4.port, 9100)
    XCTAssertEqual(ipv4.id, "192.168.1.50:9100")

    let ipv6Unbracketed = try TcpAddress.parse(host: "::1", rawPort: 9100)
    XCTAssertEqual(ipv6Unbracketed.host, "::1")
    XCTAssertEqual(ipv6Unbracketed.id, "[::1]:9100")

    let ipv6Bracketed = try TcpAddress.parse(host: "[::1]", rawPort: 9100)
    XCTAssertEqual(ipv6Bracketed.host, "::1")
    XCTAssertEqual(ipv6Bracketed.id, "[::1]:9100")

    let upperHost = try TcpAddress.parse(host: "Printer-Kitchen.LOCAL", rawPort: 9101)
    XCTAssertEqual(upperHost.id, "printer-kitchen.local:9101")

    XCTAssertThrowsError(try TcpAddress.parse(host: "   ", rawPort: 9100))
    XCTAssertThrowsError(try TcpAddress.parse(host: "127.0.0.1", rawPort: 0))
    XCTAssertThrowsError(try TcpAddress.parse(host: "127.0.0.1", rawPort: 65_536))
    XCTAssertThrowsError(try TcpAddress.parse(host: "127.0.0.1", rawPort: 9100.5))
    XCTAssertThrowsError(try TcpAddress.parse(host: "127.0.0.1", rawPort: .nan))
    XCTAssertThrowsError(try TcpAddress.parse(host: "127.0.0.1", rawPort: 1e30))

    // Huge finite timeouts clamp safely without Swift Int overflow traps
    let clamped = try TcpConnectConfig(port: 9100, timeoutMs: 1e30, keepAlive: true, noDelay: true)
    XCTAssertEqual(clamped.timeoutMs, TcpConstants.maxConnectTimeoutMs)

    // Subnet prefix validation
    XCTAssertEqual(try TcpValidation.validateSubnetPrefix("192.168.01"), "192.168.1")
    XCTAssertThrowsError(try TcpValidation.validateSubnetPrefix("192.168"))
    XCTAssertThrowsError(try TcpValidation.validateSubnetPrefix("192.168.256"))
    XCTAssertThrowsError(try TcpValidation.validateSubnetPrefix("192.168.-1"))
    XCTAssertThrowsError(try TcpValidation.validateSubnetPrefix("abc.def.ghi"))

    // Send watchdog scaling matches Android formula
    XCTAssertEqual(
      TcpValidation.computeSendWatchdogMs(payloadSize: 100, connectTimeoutMs: 5_000, chunkSize: 4096, delayMs: 0),
      10_000
    )
    XCTAssertEqual(
      TcpValidation.computeSendWatchdogMs(payloadSize: 100_000, connectTimeoutMs: 5_000, chunkSize: 1024, delayMs: 50),
      14_900
    )
    XCTAssertEqual(
      TcpValidation.computeSendWatchdogMs(payloadSize: 100_000_000, connectTimeoutMs: 500_000, chunkSize: 1, delayMs: 60_000),
      600_000
    )

    // Bonjour Info.plist normalization check (handles with/without trailing dot and case)
    XCTAssertTrue(
      TcpNetworkHelpers.hasBonjourServiceConfigured(
        "_pdl-datastream._tcp",
        declaredServices: ["_pdl-datastream._tcp"]
      )
    )
    XCTAssertTrue(
      TcpNetworkHelpers.hasBonjourServiceConfigured(
        "_pdl-datastream._tcp.",
        declaredServices: ["_PDL-DATASTREAM._TCP."]
      )
    )
    XCTAssertFalse(
      TcpNetworkHelpers.hasBonjourServiceConfigured(
        "_pdl-datastream._tcp",
        declaredServices: ["_ipp._tcp"]
      )
    )
    XCTAssertFalse(
      TcpNetworkHelpers.hasBonjourServiceConfigured(
        "_pdl-datastream._tcp",
        declaredServices: nil
      )
    )
  }

  // MARK: - Live Socket Integration Tests

  func testConnectChunkedWriteAndEvents() throws {
    let server = try MockTcpPrinterServer()
    defer { server.stop() }

    let manager = TcpManager()
    defer { manager.dispose() }

    let connectedExp = expectation(description: "onConnected emitted")
    let disconnectedExp = expectation(description: "onDisconnected emitted")
    var disconnectCount = 0

    let unsubConnected = try manager.onConnected { dev in
      XCTAssertEqual(dev.id, "127.0.0.1:\(server.port)")
      XCTAssertTrue(dev.connected)
      connectedExp.fulfill()
    }
    let unsubDisconnected = try manager.onDisconnected { id, host, port in
      XCTAssertEqual(id, "127.0.0.1:\(server.port)")
      XCTAssertEqual(host, "127.0.0.1")
      XCTAssertEqual(Int(port), server.port)
      disconnectCount += 1
      if disconnectCount == 1 {
        disconnectedExp.fulfill()
      }
    }
    defer {
      unsubConnected()
      unsubDisconnected()
    }

    let opts = NativeTcpConnectOptions(
      port: Double(server.port),
      timeoutMs: 3_000,
      keepAlive: true,
      noDelay: true
    )
    let dev = try awaitPromise(try manager.connect(host: "127.0.0.1", options: opts))
    XCTAssertEqual(dev.id, "127.0.0.1:\(server.port)")
    XCTAssertEqual(dev.source, "direct")
    XCTAssertTrue(dev.connected)

    let connectedList = try awaitPromise(try manager.getConnectedDevices())
    XCTAssertEqual(connectedList.count, 1)
    XCTAssertEqual(connectedList[0].id, dev.id)

    // Write ESC/POS-like bytes across multiple chunks with a short inter-chunk delay
    let expected: [UInt8] = [0x1B, 0x40] + Array("HELLO THERMAL PRINTER!\n".utf8) + [0x1D, 0x56, 0x00]
    let bytesReceivedExp = expectation(description: "server received all bytes")
    var fulfilled = false
    server.onBytesReceived = { _, _ in
      if !fulfilled && server.allReceivedBytes().count >= expected.count {
        fulfilled = true
        bytesReceivedExp.fulfill()
      }
    }

    let written = try awaitPromise(
      try manager.write(
        connectionId: dev.id,
        data: makeBuffer(expected),
        options: NativeWriteOptions(chunkSize: 7, delayMs: 5)
      )
    )
    XCTAssertEqual(Int(written), expected.count)

    wait(for: [connectedExp, bytesReceivedExp], timeout: 5.0)
    XCTAssertEqual(Array(server.allReceivedBytes()), expected)

    try awaitPromise(try manager.disconnect(connectionId: dev.id))
    wait(for: [disconnectedExp], timeout: 5.0)
    XCTAssertEqual(disconnectCount, 1)

    let afterDisconnect = try awaitPromise(try manager.getConnectedDevices())
    XCTAssertTrue(afterDisconnect.isEmpty)
  }

  func testTwoWayReadCoalescingTimeoutAndPeerEof() throws {
    let server = try MockTcpPrinterServer()
    defer { server.stop() }

    let manager = TcpManager()
    defer { manager.dispose() }

    let disconnectedExp = expectation(description: "peer EOF emits onDisconnected once")
    var disconnectCount = 0
    let unsub = try manager.onDisconnected { _, _, _ in
      disconnectCount += 1
      if disconnectCount == 1 {
        disconnectedExp.fulfill()
      }
    }
    defer { unsub() }

    let opts = NativeTcpConnectOptions(
      port: Double(server.port),
      timeoutMs: 3_000,
      keepAlive: true,
      noDelay: true
    )
    let dev = try awaitPromise(try manager.connect(host: "127.0.0.1", options: opts))

    // 1. Read timeout with no response returns empty ArrayBuffer (Android parity)
    let emptyBuf = try awaitPromise(try manager.read(connectionId: dev.id, timeoutMs: 80))
    XCTAssertEqual(emptyBuf.size, 0)

    // 2. Multi-packet coalescing: server sends two packets 5ms apart after receiving a DLE EOT probe
    server.onBytesReceived = { conn, _ in
      conn.send(content: Data([0x16, 0x00]), completion: .contentProcessed { _ in })
      DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(5)) {
        conn.send(content: Data([0x04, 0x0F]), completion: .contentProcessed { _ in })
      }
    }

    _ = try awaitPromise(
      try manager.write(
        connectionId: dev.id,
        data: makeBuffer([0x10, 0x04, 0x01]),
        options: NativeWriteOptions(chunkSize: 4096, delayMs: 0)
      )
    )

    let coalesced = try awaitPromise(try manager.read(connectionId: dev.id, timeoutMs: 500))
    XCTAssertEqual(bytesFromBuffer(coalesced), [0x16, 0x00, 0x04, 0x0F])

    // 3. Peer closes connection -> onDisconnected fires once & subsequent read throws DISCONNECTED
    server.closeAllClients()
    wait(for: [disconnectedExp], timeout: 5.0)
    XCTAssertEqual(disconnectCount, 1)

    XCTAssertThrowsError(
      try awaitPromise(try manager.read(connectionId: dev.id, timeoutMs: 200))
    ) { error in
      XCTAssertTrue(
        error.localizedDescription.contains("[ESCPOS_ERR:DISCONNECTED]"),
        "Expected DISCONNECTED error, got: \(error.localizedDescription)"
      )
    }
  }

  func testMultiPrinterIsolationAndReconnectReplacement() throws {
    let serverA = try MockTcpPrinterServer()
    let serverB = try MockTcpPrinterServer()
    defer {
      serverA.stop()
      serverB.stop()
    }

    let manager = TcpManager()
    defer { manager.dispose() }

    let devA = try awaitPromise(
      try manager.connect(
        host: "127.0.0.1",
        options: NativeTcpConnectOptions(port: Double(serverA.port), timeoutMs: 3_000, keepAlive: true, noDelay: true)
      )
    )
    let devB = try awaitPromise(
      try manager.connect(
        host: "127.0.0.1",
        options: NativeTcpConnectOptions(port: Double(serverB.port), timeoutMs: 3_000, keepAlive: true, noDelay: true)
      )
    )

    XCTAssertEqual(try awaitPromise(try manager.getConnectedDevices()).count, 2)

    // Disconnect printer A -> printer B remains connected and writable
    try awaitPromise(try manager.disconnect(connectionId: devA.id))
    let remaining = try awaitPromise(try manager.getConnectedDevices())
    XCTAssertEqual(remaining.count, 1)
    XCTAssertEqual(remaining[0].id, devB.id)

    let writtenB = try awaitPromise(
      try manager.write(
        connectionId: devB.id,
        data: makeBuffer([0x1B, 0x40, 0x42]),
        options: NativeWriteOptions(chunkSize: 4096, delayMs: 0)
      )
    )
    XCTAssertEqual(Int(writtenB), 3)

    // Reconnect to printer B -> replaces old connection, emits disconnected for old one,
    // and keeps the NEW connection active in `connections` (instance-identity removal!)
    let oldDisconnectedExp = expectation(description: "old B emits disconnected on reconnect")
    let unsub = try manager.onDisconnected { id, _, _ in
      if id == devB.id {
        oldDisconnectedExp.fulfill()
      }
    }
    defer { unsub() }

    _ = try awaitPromise(
      try manager.connect(
        host: "127.0.0.1",
        options: NativeTcpConnectOptions(port: Double(serverB.port), timeoutMs: 3_000, keepAlive: true, noDelay: true)
      )
    )
    wait(for: [oldDisconnectedExp], timeout: 5.0)
    unsub()

    let afterReconnect = try awaitPromise(try manager.getConnectedDevices())
    XCTAssertEqual(afterReconnect.count, 1)
    XCTAssertEqual(afterReconnect[0].id, devB.id)

    // Disconnect all via empty string
    try awaitPromise(try manager.disconnect(connectionId: ""))
    XCTAssertTrue(try awaitPromise(try manager.getConnectedDevices()).isEmpty)
  }

  func testOneShotSendDeliversAllBytesAndGracefulFin() throws {
    let server = try MockTcpPrinterServer()
    defer { server.stop() }

    let payload = [UInt8](repeating: 0x41, count: 8_192)
    let eofExp = expectation(description: "server receives full payload and clean FIN/EOF")
    server.onClientEof = {
      eofExp.fulfill()
    }

    let manager = TcpManager()
    defer { manager.dispose() }

    let written = try awaitPromise(
      try manager.send(
        host: "127.0.0.1",
        data: makeBuffer(payload),
        connectOptions: NativeTcpConnectOptions(port: Double(server.port), timeoutMs: 3_000, keepAlive: true, noDelay: true),
        writeOptions: NativeWriteOptions(chunkSize: 2_048, delayMs: 2)
      )
    )

    XCTAssertEqual(Int(written), payload.count)
    wait(for: [eofExp], timeout: 5.0)
    XCTAssertEqual(Array(server.allReceivedBytes()), payload)
    XCTAssertTrue(server.hasSeenEof())
    XCTAssertTrue(try awaitPromise(try manager.getConnectedDevices()).isEmpty)
  }

  func testPingReachableAndClosedPort() throws {
    let server = try MockTcpPrinterServer()
    let openPort = server.port

    let manager = TcpManager()
    defer { manager.dispose() }

    let reachable = try awaitPromise(
      try manager.ping(
        host: "127.0.0.1",
        options: NativeTcpConnectOptions(port: Double(openPort), timeoutMs: 2_000, keepAlive: true, noDelay: true)
      )
    )
    XCTAssertTrue(reachable)

    // Stop open server and probe a deterministically closed loopback port -> ping returns false
    server.stop()
    let closedReservation = try ClosedLoopbackPort()
    defer { _ = closedReservation }

    let unreachable = try awaitPromise(
      try manager.ping(
        host: "127.0.0.1",
        options: NativeTcpConnectOptions(port: Double(closedReservation.port), timeoutMs: 1_000, keepAlive: true, noDelay: true)
      )
    )
    XCTAssertFalse(unreachable)
  }

  func testIpv6LoopbackConnectAndCanonicalId() throws {
    let server = try MockTcpPrinterServer()
    defer { server.stop() }

    let manager = TcpManager()
    defer { manager.dispose() }

    let dev = try awaitPromise(
      try manager.connect(
        host: "[::1]",
        options: NativeTcpConnectOptions(port: Double(server.port), timeoutMs: 3_000, keepAlive: true, noDelay: true)
      )
    )
    XCTAssertEqual(dev.host, "::1")
    XCTAssertEqual(dev.id, "[::1]:\(server.port)")

    try awaitPromise(try manager.disconnect(connectionId: dev.id))
  }

  func testConnectFailureEmitsConnectionFailedAndStructuredError() throws {
    let closedReservation = try ClosedLoopbackPort()
    defer { _ = closedReservation }
    let closedPort = closedReservation.port

    let manager = TcpManager()
    defer { manager.dispose() }

    let failedExp = expectation(description: "onConnectionFailed emitted")
    let unsub = try manager.onConnectionFailed { id, host, port, reason in
      XCTAssertEqual(id, "127.0.0.1:\(closedPort)")
      XCTAssertEqual(host, "127.0.0.1")
      XCTAssertEqual(Int(port), closedPort)
      XCTAssertFalse(reason.isEmpty)
      failedExp.fulfill()
    }
    defer { unsub() }

    XCTAssertThrowsError(
      try awaitPromise(
        try manager.connect(
          host: "127.0.0.1",
          options: NativeTcpConnectOptions(port: Double(closedPort), timeoutMs: 1_500, keepAlive: true, noDelay: true)
        )
      )
    ) { error in
      let msg = error.localizedDescription
      XCTAssertTrue(
        msg.contains("[ESCPOS_ERR:CONNECTION_FAILED]") || msg.contains("[ESCPOS_ERR:CONNECTION_TIMEOUT]"),
        "Unexpected error: \(msg)"
      )
    }

    wait(for: [failedExp], timeout: 5.0)
  }

  func testSubnetScannerDiscoversLocalMockPrinterAndStopsCleanly() throws {
    let server = try MockTcpPrinterServer()
    defer { server.stop() }

    let manager = TcpManager()
    defer { manager.dispose() }

    let foundExp = expectation(description: "subnet scanner finds 127.0.0.1 mock printer")
    let finishedExp = expectation(description: "onScanFinished fires when stopped")
    var foundId: String?
    var foundSource: String?

    let unsubFound = try manager.onDeviceFound { dev in
      if dev.host == "127.0.0.1" && Int(dev.port) == server.port && foundId == nil {
        foundId = dev.id
        foundSource = dev.source
        foundExp.fulfill()
      }
    }
    let unsubFinished = try manager.onScanFinished {
      finishedExp.fulfill()
    }
    defer {
      unsubFound()
      unsubFinished()
    }

    try awaitPromise(
      try manager.startScan(
        options: NativeTcpScanOptions(
          ports: [Double(server.port)],
          timeoutMs: 4_000,
          probeTimeoutMs: 150,
          useMdns: false,
          useSubnetScan: true,
          subnetPrefix: "127.0.0"
        )
      )
    )

    wait(for: [foundExp], timeout: 4.0)
    XCTAssertEqual(foundId, "127.0.0.1:\(server.port)")
    XCTAssertEqual(foundSource, "subnet")

    try awaitPromise(try manager.stopScan())
    wait(for: [finishedExp], timeout: 3.0)
  }

  func testAutoDetectedSubnetScanFindsServerOnLocalHostIp() throws {
    // Only runs when a local IPv4 LAN interface (e.g. en0) is active.
    guard let localSubnet = TcpNetworkHelpers.detectLocalIpv4Subnet() else {
      return
    }

    let server = try MockTcpPrinterServer()
    defer { server.stop() }

    let manager = TcpManager()
    defer { manager.dispose() }

    // Skip gracefully on virtualized CI hosts whose firewall blocks hairpin traffic to ownIp.
    let hairpinReachable = try awaitPromise(
      try manager.ping(
        host: localSubnet.ownIp,
        options: NativeTcpConnectOptions(
          port: Double(server.port),
          timeoutMs: 3_000,
          keepAlive: true,
          noDelay: true
        )
      )
    )
    try XCTSkipUnless(
      hairpinReachable,
      "Host network/firewall blocks hairpin TCP connect to \(localSubnet.ownIp)"
    )

    let foundExp = expectation(description: "auto-detected subnet scan discovers ownIp mock server")
    let finishedExp = expectation(description: "onScanFinished fires when stopped")
    var discoveredHost: String?

    let unsubFound = try manager.onDeviceFound { dev in
      if dev.host == localSubnet.ownIp && Int(dev.port) == server.port && discoveredHost == nil {
        discoveredHost = dev.host
        foundExp.fulfill()
      }
    }
    let unsubFinished = try manager.onScanFinished {
      finishedExp.fulfill()
    }
    defer {
      unsubFound()
      unsubFinished()
    }

    try awaitPromise(
      try manager.startScan(
        options: NativeTcpScanOptions(
          ports: [Double(server.port)],
          timeoutMs: 15_000,
          probeTimeoutMs: 1_500,
          useMdns: false,
          useSubnetScan: true,
          subnetPrefix: ""
        )
      )
    )

    wait(for: [foundExp], timeout: 15.0)
    XCTAssertEqual(discoveredHost, localSubnet.ownIp)

    try awaitPromise(try manager.stopScan())
    wait(for: [finishedExp], timeout: 5.0)
  }

  func testMdnsPreflightEmitsPolicyDeniedWhenInfoPlistMissingBonjourService() throws {
    // CocoaPods' generated AppHost test bundle intentionally does not declare NSBonjourServices.
    guard !TcpNetworkHelpers.hasBonjourServiceConfigured(TcpConstants.mdnsServiceType) else {
      return
    }

    let manager = TcpManager()
    defer { manager.dispose() }

    let failedExp = expectation(description: "onScanFailed emitted with -65570")
    let finishedExp = expectation(description: "onScanFinished emitted cleanly")
    var failedCode: Int?
    var failedReason: String?

    let unsubFailed = try manager.onScanFailed { code, reason in
      failedCode = Int(code)
      failedReason = reason
      failedExp.fulfill()
    }
    let unsubFinished = try manager.onScanFinished {
      finishedExp.fulfill()
    }
    defer {
      unsubFailed()
      unsubFinished()
    }

    try awaitPromise(
      try manager.startScan(
        options: NativeTcpScanOptions(
          ports: [9100],
          timeoutMs: 2_000,
          probeTimeoutMs: 150,
          useMdns: true,
          useSubnetScan: false,
          subnetPrefix: ""
        )
      )
    )

    wait(for: [failedExp, finishedExp], timeout: 3.0)
    XCTAssertEqual(failedCode, TcpConstants.errLocalNetworkPermissionDenied)
    XCTAssertTrue(failedReason?.contains("NSBonjourServices") == true)
    XCTAssertTrue(failedReason?.contains("NSLocalNetworkUsageDescription") == true)
  }

  func testLocalNetworkPermissionHelpersAndConnectFailurePolicy() throws {
    // Info.plist usage description helper
    XCTAssertTrue(TcpNetworkHelpers.hasLocalNetworkUsageDescription(value: "Discover LAN printers"))
    XCTAssertFalse(TcpNetworkHelpers.hasLocalNetworkUsageDescription(value: "   "))
    XCTAssertFalse(TcpNetworkHelpers.hasLocalNetworkUsageDescription(value: nil))

    // Definitive failures fail-fast (port closed, DNS policy denied, DNS no such name)
    XCTAssertTrue(
      TcpNetworkHelpers.isDefinitiveConnectFailure(error: .posix(.ECONNREFUSED), path: nil)
    )
    XCTAssertTrue(
      TcpNetworkHelpers.isDefinitiveConnectFailure(
        error: .dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied)),
        path: nil
      )
    )
    XCTAssertTrue(
      TcpNetworkHelpers.isDefinitiveConnectFailure(
        error: .dns(DNSServiceErrorType(kDNSServiceErr_NoSuchName)),
        path: nil
      )
    )

    // Transient waiting errors while iOS Local Network prompt may still be on screen MUST NOT fail-fast
    XCTAssertFalse(
      TcpNetworkHelpers.isDefinitiveConnectFailure(error: .posix(.EHOSTUNREACH), path: nil)
    )
    XCTAssertFalse(
      TcpNetworkHelpers.isDefinitiveConnectFailure(error: .posix(.ENETUNREACH), path: nil)
    )
    XCTAssertFalse(
      TcpNetworkHelpers.isDefinitiveConnectFailure(error: .posix(.EPERM), path: nil)
    )
  }

  func testDisconnectAndWaitAndCaseInsensitiveConnectionId() throws {
    let server = try MockTcpPrinterServer()
    defer { server.stop() }

    let manager = TcpManager()
    defer { manager.dispose() }

    // Connect with uppercase hostname -> canonical ID is lowercase `localhost:<port>`
    let dev = try awaitPromise(
      try manager.connect(
        host: "LOCALHOST",
        options: NativeTcpConnectOptions(
          port: Double(server.port),
          timeoutMs: 3_000,
          keepAlive: true,
          noDelay: true
        )
      )
    )
    XCTAssertEqual(dev.id, "localhost:\(server.port)")

    // Write and disconnect using uppercase ID should still match canonical lowercase entry
    let written = try awaitPromise(
      try manager.write(
        connectionId: "LOCALHOST:\(server.port)",
        data: makeBuffer([0x1B, 0x40]),
        options: NativeWriteOptions(chunkSize: 4096, delayMs: 0)
      )
    )
    XCTAssertEqual(Int(written), 2)

    try awaitPromise(try manager.disconnect(connectionId: "LOCALHOST:\(server.port)"))
    XCTAssertTrue(try awaitPromise(try manager.getConnectedDevices()).isEmpty)

    // Immediate follow-up one-shot send right after disconnect completes cleanly without socket race
    let sent = try awaitPromise(
      try manager.send(
        host: "127.0.0.1",
        data: makeBuffer([0x1B, 0x40, 0x0A]),
        connectOptions: NativeTcpConnectOptions(
          port: Double(server.port),
          timeoutMs: 3_000,
          keepAlive: true,
          noDelay: true
        ),
        writeOptions: NativeWriteOptions(chunkSize: 4096, delayMs: 0)
      )
    )
    XCTAssertEqual(Int(sent), 3)
  }
}
