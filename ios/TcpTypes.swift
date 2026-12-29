import Darwin
import Foundation
import Network
import NitroModules
import dnssd

// MARK: - Constants

enum TcpConstants {
  static let defaultPort = 9100
  static let defaultConnectTimeoutMs = 5_000
  static let maxConnectTimeoutMs = 600_000
  static let defaultReadTimeoutMs = 1_000
  static let maxReadTimeoutMs = 600_000
  static let readCoalesceMs = 20
  static let maxReadCoalesceTotalMs = 500
  static let maxReceiveBufferBytes = 64 * 1024
  static let receiveChunkLength = 4_096

  static let maxChunkSize = 16 * 1024 * 1024
  static let maxWriteDelayMs = 60_000
  static let maxSendWatchdogMs = 600_000

  static let defaultScanTimeoutMs = 5_000
  static let perPortScanTimeoutMs = 3_500
  static let maxScanTimeoutMs = 300_000
  static let defaultProbeTimeoutMs = 300
  static let maxProbeTimeoutMs = 30_000
  static let mdnsResolveTimeoutMs = 2_000
  static let subnetPoolSize = 32

  static let mdnsServiceType = "_pdl-datastream._tcp"
  static let errLocalNetworkPermissionDenied = -65_570
  static let errNoDiscoverySource = -1
}

// MARK: - Structured Error Model

enum TcpError: Error, LocalizedError, Sendable {
  case invalidArgument(String)
  case permissionDenied(String)
  case connectionTimeout(String)
  case connectionFailed(String)
  case disconnected(String)
  case writeFailed(String)
  case internalError(String)

  var code: String {
    switch self {
    case .invalidArgument: return "INVALID_ARGUMENT"
    case .permissionDenied: return "PERMISSION_DENIED"
    case .connectionTimeout: return "CONNECTION_TIMEOUT"
    case .connectionFailed: return "CONNECTION_FAILED"
    case .disconnected: return "DISCONNECTED"
    case .writeFailed: return "WRITE_FAILED"
    case .internalError: return "INTERNAL_ERROR"
    }
  }

  var message: String {
    switch self {
    case .invalidArgument(let msg),
         .permissionDenied(let msg),
         .connectionTimeout(let msg),
         .connectionFailed(let msg),
         .disconnected(let msg),
         .writeFailed(let msg),
         .internalError(let msg):
      return msg
    }
  }

  var isPermissionDenied: Bool {
    if case .permissionDenied = self { return true }
    return false
  }

  var errorDescription: String? {
    "[ESCPOS_ERR:\(code)] \(message)"
  }

  func toRuntimeError() -> Error {
    RuntimeError.error(withMessage: errorDescription ?? "[ESCPOS_ERR:\(code)] \(message)")
  }
}

// MARK: - Value Types & Validation

struct TcpAddress: Hashable, Sendable {
  let host: String
  let port: Int
  let id: String

  var nwPort: NWEndpoint.Port {
    // Safe because `parse` guarantees `1...65535` (non-zero UInt16).
    NWEndpoint.Port(rawValue: UInt16(port))!
  }

  var nwHost: NWEndpoint.Host {
    NWEndpoint.Host(host)
  }

  /// Canonical connection ID: lowercase hostname and bracketed IPv6 (`[::1]:9100`).
  static func formatId(host: String, port: Int) -> String {
    let clean = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let formattedHost =
      if clean.contains(":") && !clean.hasPrefix("[") {
        "[\(clean)]"
      } else {
        clean
      }
    return "\(formattedHost):\(port)"
  }

  static func parse(host rawHost: String, rawPort: Double) throws -> TcpAddress {
    let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
    let unwrapped: String
    if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count > 2 {
      unwrapped = String(trimmed.dropFirst().dropLast())
        .trimmingCharacters(in: .whitespacesAndNewlines)
    } else {
      unwrapped = trimmed
    }

    guard !unwrapped.isEmpty else {
      throw TcpError.invalidArgument("TCP host must not be empty")
    }

    let port = try TcpValidation.parsePort(rawPort, label: "TCP port")
    return TcpAddress(host: unwrapped, port: port, id: formatId(host: unwrapped, port: port))
  }
}

struct TcpConnectConfig: Sendable {
  let port: Int
  let timeoutMs: Int
  let keepAlive: Bool
  let noDelay: Bool

  init(port: Double, timeoutMs: Double, keepAlive: Bool, noDelay: Bool) throws {
    self.port = try TcpValidation.parsePort(port, label: "TCP port")
    let parsedTimeout = try TcpValidation.parseNonNegativeInt(
      timeoutMs,
      max: TcpConstants.maxConnectTimeoutMs,
      fieldName: "timeoutMs"
    )
    self.timeoutMs = parsedTimeout > 0 ? parsedTimeout : TcpConstants.defaultConnectTimeoutMs
    self.keepAlive = keepAlive
    self.noDelay = noDelay
  }
}

struct TcpWriteConfig: Sendable {
  let chunkSize: Int
  let delayMs: Int

  init(chunkSize: Double, delayMs: Double) throws {
    self.chunkSize = try TcpValidation.parseNonNegativeInt(
      chunkSize,
      max: TcpConstants.maxChunkSize,
      fieldName: "chunkSize"
    )
    self.delayMs = try TcpValidation.parseNonNegativeInt(
      delayMs,
      max: TcpConstants.maxWriteDelayMs,
      fieldName: "delayMs"
    )
  }
}

struct TcpScanConfig: Sendable {
  let ports: [Int]
  let timeoutMs: Int
  let probeTimeoutMs: Int
  let useMdns: Bool
  let useSubnetScan: Bool
  let subnetPrefix: String

  init(
    rawPorts: [Double],
    timeoutMs: Double,
    probeTimeoutMs: Double,
    useMdns: Bool,
    useSubnetScan: Bool,
    subnetPrefix: String
  ) throws {
    guard useMdns || useSubnetScan else {
      throw TcpError.invalidArgument("At least one of useMdns or useSubnetScan must be true")
    }

    if rawPorts.isEmpty {
      self.ports = [TcpConstants.defaultPort]
    } else {
      var seen = Set<Int>()
      var uniquePorts: [Int] = []
      uniquePorts.reserveCapacity(rawPorts.count)
      for raw in rawPorts {
        let port = try TcpValidation.parsePort(raw, label: "TCP scan port")
        if seen.insert(port).inserted {
          uniquePorts.append(port)
        }
      }
      self.ports = uniquePorts
    }

    let parsedTimeout = try TcpValidation.parseNonNegativeInt(
      timeoutMs,
      max: TcpConstants.maxScanTimeoutMs,
      fieldName: "timeoutMs"
    )
    let defaultTimeout = min(
      max(TcpConstants.defaultScanTimeoutMs, self.ports.count * TcpConstants.perPortScanTimeoutMs),
      TcpConstants.maxScanTimeoutMs
    )
    self.timeoutMs = parsedTimeout > 0 ? parsedTimeout : defaultTimeout

    let parsedProbe = try TcpValidation.parseNonNegativeInt(
      probeTimeoutMs,
      max: TcpConstants.maxProbeTimeoutMs,
      fieldName: "probeTimeoutMs"
    )
    self.probeTimeoutMs = parsedProbe > 0 ? parsedProbe : TcpConstants.defaultProbeTimeoutMs

    self.useMdns = useMdns
    self.useSubnetScan = useSubnetScan

    let trimmedPrefix = subnetPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedPrefix.isEmpty {
      self.subnetPrefix = try TcpValidation.validateSubnetPrefix(trimmedPrefix)
    } else {
      self.subnetPrefix = ""
    }
  }
}

struct TcpDeviceSnapshot: Sendable {
  let id: String
  let host: String
  let port: Int
  let name: String
  let source: String
  let connected: Bool

  func toNative() -> NativeTcpDevice {
    NativeTcpDevice(
      id: id,
      host: host,
      port: Double(port),
      name: name,
      source: source,
      connected: connected
    )
  }
}

struct LocalIpv4Subnet: Sendable {
  let prefix: String
  let ownIp: String
  let interfaceName: String
}

// MARK: - Validation Helpers

enum TcpValidation {
  static func parsePort(_ value: Double, label: String) throws -> Int {
    guard value.isFinite, value.rounded(.towardZero) == value, value >= 1, value <= 65_535 else {
      throw TcpError.invalidArgument(
        "Invalid \(label) (expected integer 1–65535): \(value)"
      )
    }
    return Int(value)
  }

  /// Validates a finite non-negative integer, clamping huge finite values in the Double domain
  /// before converting to `Int` to prevent Swift integer overflow traps.
  static func parseNonNegativeInt(
    _ value: Double,
    max maxValue: Int,
    fieldName: String
  ) throws -> Int {
    guard value.isFinite, value >= 0, value.rounded(.towardZero) == value else {
      throw TcpError.invalidArgument(
        "\(fieldName) must be a non-negative integer (received \(value))"
      )
    }
    let clamped = min(value, Double(maxValue))
    return Int(clamped)
  }

  static func validateSubnetPrefix(_ prefix: String) throws -> String {
    let parts = prefix.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3 else {
      throw TcpError.invalidArgument(
        "Invalid IPv4 subnetPrefix (expected e.g. \"192.168.1\"): \(prefix)"
      )
    }
    var normalized: [String] = []
    normalized.reserveCapacity(3)
    for part in parts {
      guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }),
            let octet = Int(part), (0...255).contains(octet)
      else {
        throw TcpError.invalidArgument(
          "Invalid IPv4 subnetPrefix (expected e.g. \"192.168.1\"): \(prefix)"
        )
      }
      normalized.append(String(octet))
    }
    return normalized.joined(separator: ".")
  }

  /// Scales one-shot send watchdog budget with payload chunk count and inter-chunk delay
  /// so large raster receipts do not time out prematurely while stalled peers remain bounded.
  static func computeSendWatchdogMs(
    payloadSize: Int,
    connectTimeoutMs: Int,
    chunkSize: Int,
    delayMs: Int
  ) -> Int {
    let chunkCount = chunkSize > 0 ? (payloadSize / chunkSize) + 1 : 0
    let safeDelay = min(max(delayMs, 0), TcpConstants.maxWriteDelayMs)
    let estimatedChunkDelay =
      if chunkCount > 0 && safeDelay > 0 {
        min(min(chunkCount, 10_000) * safeDelay, TcpConstants.maxSendWatchdogMs)
      } else {
        0
      }
    let baseTimeout = max(min(connectTimeoutMs, 300_000) * 2, 10_000)
    return min(baseTimeout + estimatedChunkDelay, TcpConstants.maxSendWatchdogMs)
  }
}

// MARK: - Network Error, Permission, and Interface Helpers

enum TcpNetworkHelpers {
  static func isLocalNetworkDenied(error: NWError?, path: NWPath?) -> Bool {
    if #available(iOS 14.2, *), path?.unsatisfiedReason == .localNetworkDenied {
      return true
    }
    if case let .dns(dnsError) = error, Int32(dnsError) == Int32(kDNSServiceErr_PolicyDenied) {
      return true
    }
    return false
  }

  /// Returns true when a `.waiting(error)` transition indicates a definitive failure
  /// rather than a transient wait for connectivity or an unanswered iOS Local Network prompt.
  ///
  /// IMPORTANT: On iOS 14+, while the Local Network system permission dialog is still on screen,
  /// `Network.framework` can transiently report `.waiting(.posix(.EHOSTUNREACH / .ENETUNREACH / .EPERM))`
  /// before transitioning to `.ready` once the user taps "Allow". We therefore do NOT fail-fast on
  /// those POSIX codes unless `path.unsatisfiedReason == .localNetworkDenied`.
  static func isDefinitiveConnectFailure(error: NWError, path: NWPath?) -> Bool {
    if isLocalNetworkDenied(error: error, path: path) {
      return true
    }
    switch error {
    case .posix(let code):
      switch code {
      case .ECONNREFUSED, .ECONNRESET, .ECONNABORTED, .ETIMEDOUT,
           .EADDRNOTAVAIL, .EAFNOSUPPORT:
        return true
      default:
        return false
      }
    case .dns(let dnsError):
      switch Int32(dnsError) {
      case Int32(kDNSServiceErr_PolicyDenied),
           Int32(kDNSServiceErr_NoSuchRecord),
           Int32(kDNSServiceErr_NoSuchName),
           Int32(kDNSServiceErr_BadParam),
           Int32(kDNSServiceErr_Invalid):
        return true
      default:
        return false
      }
    case .tls:
      return true
    default:
      return false
    }
  }

  static func localNetworkDeniedMessage(action: String, bundle: Bundle = .main) -> String {
    if !hasLocalNetworkUsageDescription(bundle: bundle) {
      return "Local network permission denied while \(action). "
        + "Missing NSLocalNetworkUsageDescription in Info.plist — add it and enable Local Network access in iOS Settings."
    }
    return "Local network permission denied while \(action). "
      + "Enable Local Network access for this app in iOS Settings."
  }

  static func mapConnectError(_ error: NWError, path: NWPath?, target: String) -> TcpError {
    if isLocalNetworkDenied(error: error, path: path) {
      return .permissionDenied(localNetworkDeniedMessage(action: "connecting to \(target)"))
    }
    if case .posix(.ETIMEDOUT) = error {
      return .connectionTimeout("Timed out connecting to \(target): \(error.localizedDescription)")
    }
    return .connectionFailed("Failed to connect to \(target): \(error.localizedDescription)")
  }

  static func hasLocalNetworkUsageDescription(bundle: Bundle = .main) -> Bool {
    let value = bundle.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String
    return hasLocalNetworkUsageDescription(value: value)
  }

  static func hasLocalNetworkUsageDescription(value: String?) -> Bool {
    guard let value else { return false }
    return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  static func hasBonjourServiceConfigured(
    _ serviceType: String = TcpConstants.mdnsServiceType,
    bundle: Bundle = .main
  ) -> Bool {
    let declared = bundle.object(forInfoDictionaryKey: "NSBonjourServices") as? [String]
    return hasBonjourServiceConfigured(serviceType, declaredServices: declared)
  }

  static func hasBonjourServiceConfigured(
    _ serviceType: String,
    declaredServices: [String]?
  ) -> Bool {
    guard let declared = declaredServices else {
      return false
    }
    let normalizedTarget = normalizeServiceType(serviceType)
    return declared.contains { normalizeServiceType($0) == normalizedTarget }
  }

  private static func normalizeServiceType(_ raw: String) -> String {
    var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    while value.hasSuffix(".") {
      value.removeLast()
    }
    return value
  }

  /// Detects the active local LAN IPv4 `/24` subnet via `getifaddrs()`,
  /// prioritizing Wi-Fi (`en0`) and Ethernet (`en*`) while excluding loopback,
  /// VPN (`utun*` / `IFF_POINTOPOINT`), cellular (`pdp_ip*`), and link-local (`169.254.x.x`).
  static func detectLocalIpv4Subnet() -> LocalIpv4Subnet? {
    var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
      return nil
    }
    defer { freeifaddrs(ifaddrPointer) }

    var candidates: [(priority: Int, subnet: LocalIpv4Subnet)] = []
    var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr

    while let ptr = cursor {
      defer { cursor = ptr.pointee.ifa_next }

      let flags = ptr.pointee.ifa_flags
      let requiredFlags = UInt32(IFF_UP | IFF_RUNNING)
      guard (flags & requiredFlags) == requiredFlags else { continue }
      guard (flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
      guard (flags & UInt32(IFF_POINTOPOINT)) == 0 else { continue }

      guard let addrPtr = ptr.pointee.ifa_addr,
            addrPtr.pointee.sa_family == UInt8(AF_INET)
      else {
        continue
      }

      let name = String(cString: ptr.pointee.ifa_name)
      // Skip cellular, Apple Wireless Direct Link, and bridge/virtual tunnels.
      if name.hasPrefix("pdp_ip") || name.hasPrefix("awdl") || name.hasPrefix("llw")
        || name.hasPrefix("utun") || name.hasPrefix("ipsec")
      {
        continue
      }

      var ipBuffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
      let ipv4String: String? = addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sinPtr in
        var sinAddr = sinPtr.pointee.sin_addr
        guard inet_ntop(AF_INET, &sinAddr, &ipBuffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
          return nil
        }
        return String(cString: ipBuffer)
      }

      guard let ip = ipv4String else { continue }
      let octets = ip.split(separator: ".").compactMap { Int($0) }
      guard octets.count == 4 else { continue }

      // Skip loopback (127.x) and link-local APIPA (169.254.x).
      if octets[0] == 127 || (octets[0] == 169 && octets[1] == 254) {
        continue
      }

      let isPrivateLan =
        octets[0] == 10
        || (octets[0] == 172 && (16...31).contains(octets[1]))
        || (octets[0] == 192 && octets[1] == 168)

      let priority: Int
      if name == "en0" && isPrivateLan {
        priority = 0
      } else if name.hasPrefix("en") && isPrivateLan {
        priority = 1
      } else if isPrivateLan {
        priority = 2
      } else if name.hasPrefix("en") {
        priority = 3
      } else {
        priority = 4
      }

      let prefix = "\(octets[0]).\(octets[1]).\(octets[2])"
      candidates.append((priority, LocalIpv4Subnet(prefix: prefix, ownIp: ip, interfaceName: name)))
    }

    return candidates.min(by: { $0.priority < $1.priority })?.subnet
  }
}

// MARK: - Synchronization Primitives (iOS 15.1+ Compatible)

/// Heap-allocated `os_unfair_lock` wrapper safe for iOS 15.1+ (never copied by value).
final class TcpUnfairLock: @unchecked Sendable {
  private let storage: os_unfair_lock_t

  init() {
    storage = .allocate(capacity: 1)
    storage.initialize(to: os_unfair_lock())
  }

  deinit {
    storage.deinitialize(count: 1)
    storage.deallocate()
  }

  @inline(__always)
  func withLock<T>(_ body: () throws -> T) rethrows -> T {
    os_unfair_lock_lock(storage)
    defer { os_unfair_lock_unlock(storage) }
    return try body()
  }
}

/// Non-blocking per-key async FIFO gate so concurrent `connect()` calls to the same `host:port`
/// serialize cleanly without blocking threads or delaying connects to other printers.
final class TcpPerKeyAsyncGate: @unchecked Sendable {
  private let lock = TcpUnfairLock()
  private var activeKeys = Set<String>()
  private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

  func acquire(_ key: String) async {
    let acquiredImmediately = lock.withLock { () -> Bool in
      if activeKeys.contains(key) {
        return false
      }
      activeKeys.insert(key)
      return true
    }
    if acquiredImmediately { return }

    await withCheckedContinuation { continuation in
      let shouldResumeNow = lock.withLock { () -> Bool in
        if !activeKeys.contains(key) {
          activeKeys.insert(key)
          return true
        }
        waiters[key, default: []].append(continuation)
        return false
      }
      if shouldResumeNow {
        continuation.resume()
      }
    }
  }

  func release(_ key: String) {
    let nextWaiter: CheckedContinuation<Void, Never>? = lock.withLock {
      if var queue = waiters[key], !queue.isEmpty {
        let next = queue.removeFirst()
        if queue.isEmpty {
          waiters.removeValue(forKey: key)
        } else {
          waiters[key] = queue
        }
        return next
      }
      activeKeys.remove(key)
      return nil
    }
    nextWaiter?.resume()
  }
}

/// Thread-safe event listener registry returning idempotent unsubscribe tokens.
final class TcpListenerRegistry<Callback>: @unchecked Sendable {
  private let lock = TcpUnfairLock()
  private var nextToken: UInt64 = 1
  private var entries: [(token: UInt64, callback: Callback)] = []

  func add(_ callback: Callback) -> () -> Void {
    let token: UInt64 = lock.withLock {
      let id = nextToken
      nextToken &+= 1
      entries.append((id, callback))
      return id
    }
    return { [weak self] in
      self?.remove(token: token)
    }
  }

  func snapshot() -> [Callback] {
    lock.withLock { entries.map(\.callback) }
  }

  func removeAll() {
    lock.withLock { entries.removeAll() }
  }

  private func remove(token: UInt64) {
    lock.withLock {
      entries.removeAll { $0.token == token }
    }
  }
}

/// Helper creating a one-shot `DispatchSourceTimer` whose handler is immediately released
/// when cancelled (unlike `DispatchQueue.asyncAfter`, which retains the closure until deadline).
enum TcpTimer {
  static func makeOneShot(
    on queue: DispatchQueue,
    delayMs: Int,
    handler: @escaping () -> Void
  ) -> DispatchSourceTimer {
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + .milliseconds(max(delayMs, 0)))
    timer.setEventHandler(handler: handler)
    timer.resume()
    return timer
  }
}
