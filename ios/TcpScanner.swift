import Darwin
import Foundation
import Network
import dnssd

/// Local-network thermal printer discovery for iOS combining:
/// 1. Bonjour / DNS-SD (`_pdl-datastream._tcp`) via `NWBrowser` + `dnssd`
///    (`DNSServiceResolve` → `DNSServiceGetAddrInfo` without opening any port-9100 socket)
/// 2. Bounded-concurrency `/24` IPv4 subnet port probing (max 32 concurrent `NWConnection`
///    probes across `1...254`, excluding VPN tunnels, cellular, and link-local interfaces)
final class TcpScanner: @unchecked Sendable {
  private let isConnected: @Sendable (String) -> Bool
  private let onDeviceFound: @Sendable (TcpDeviceSnapshot) -> Void
  private let onScanFinished: @Sendable () -> Void
  private let onScanFailed: @Sendable (Int, String) -> Void

  private let queue = DispatchQueue(label: "com.vioku.escpos.tcp.scanner", qos: .userInitiated)
  private let callbackQueue: DispatchQueue

  // All mutable state below is strictly confined to `self.queue`.
  private var isShutdown = false
  private var isScanning = false
  private var scanId: UInt64 = 0
  private var activeMdnsRunning = false
  private var activeSubnetRunning = false
  private var permissionErrorEmitted = false

  private var timeoutWork: DispatchWorkItem?
  private var browser: NWBrowser?
  private var seenDevices: [String: Bool] = [:]

  private var activeResolves: [ObjectIdentifier: MdnsResolveContext] = [:]
  private var pendingTargets: ArraySlice<(ip: String, port: Int)> = []
  private var activeProbes: [ObjectIdentifier: ProbeSlot] = [:]
  private var probeTimeoutMs = TcpConstants.defaultProbeTimeoutMs

  init(
    callbackQueue: DispatchQueue = DispatchQueue(
      label: "com.vioku.escpos.tcp.scanner.events",
      qos: .userInitiated
    ),
    isConnected: @escaping @Sendable (String) -> Bool,
    onDeviceFound: @escaping @Sendable (TcpDeviceSnapshot) -> Void,
    onScanFinished: @escaping @Sendable () -> Void,
    onScanFailed: @escaping @Sendable (Int, String) -> Void
  ) {
    self.callbackQueue = callbackQueue
    self.isConnected = isConnected
    self.onDeviceFound = onDeviceFound
    self.onScanFinished = onScanFinished
    self.onScanFailed = onScanFailed
  }

  // MARK: - Public Lifecycle

  func start(config: TcpScanConfig) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      queue.async { [self] in
        guard !isShutdown else {
          continuation.resume(throwing: TcpError.disconnected("TCP scanner is shut down"))
          return
        }

        stopInternalOnQueue(notify: false)
        seenDevices.removeAll()
        permissionErrorEmitted = false

        scanId &+= 1
        let currentScanId = scanId
        isScanning = true

        let resolvedPrefix: String?
        let priorityIp: String?
        if config.useSubnetScan {
          if !config.subnetPrefix.isEmpty {
            resolvedPrefix = config.subnetPrefix
            priorityIp = nil
          } else if let detected = TcpNetworkHelpers.detectLocalIpv4Subnet() {
            resolvedPrefix = detected.prefix
            priorityIp = detected.ownIp
          } else {
            resolvedPrefix = nil
            priorityIp = nil
          }
        } else {
          resolvedPrefix = nil
          priorityIp = nil
        }

        let willRunSubnet = (resolvedPrefix != nil)
        activeSubnetRunning = willRunSubnet

        var mdnsStarted = false
        if config.useMdns {
          let hasBonjour = TcpNetworkHelpers.hasBonjourServiceConfigured(
            TcpConstants.mdnsServiceType
          )
          let hasUsageDesc = TcpNetworkHelpers.hasLocalNetworkUsageDescription()
          if hasBonjour && hasUsageDesc {
            mdnsStarted = startMdnsDiscoveryOnQueue(scanId: currentScanId)
          } else {
            var missingKeys: [String] = []
            if !hasBonjour {
              missingKeys.append("NSBonjourServices ('\(TcpConstants.mdnsServiceType)')")
            }
            if !hasUsageDesc {
              missingKeys.append("NSLocalNetworkUsageDescription")
            }
            emitScanFailed(
              code: TcpConstants.errLocalNetworkPermissionDenied,
              reason: "Missing \(missingKeys.joined(separator: " and ")) in Info.plist. "
                + "Add both keys to enable mDNS printer discovery on iOS."
            )
          }
        }
        activeMdnsRunning = mdnsStarted

        if let prefix = resolvedPrefix {
          startSubnetProbeOnQueue(
            prefix: prefix,
            priorityIp: priorityIp,
            ports: config.ports,
            probeTimeoutMs: config.probeTimeoutMs,
            scanId: currentScanId
          )
        } else if !mdnsStarted {
          isScanning = false
          activeSubnetRunning = false
          activeMdnsRunning = false
          if !config.useMdns {
            emitScanFailed(
              code: TcpConstants.errNoDiscoverySource,
              reason: "Unable to detect local IPv4 subnet for TCP scan"
            )
          } else if !permissionErrorEmitted {
            emitScanFailed(
              code: TcpConstants.errNoDiscoverySource,
              reason: "Unable to detect local IPv4 subnet and mDNS discovery could not start"
            )
          }
          emitScanFinished()
          continuation.resume(returning: ())
          return
        }

        let work = DispatchWorkItem { [weak self] in
          guard let self, self.scanId == currentScanId, self.isScanning else { return }
          self.stopInternalOnQueue(notify: true)
        }
        timeoutWork = work
        queue.asyncAfter(deadline: .now() + .milliseconds(config.timeoutMs), execute: work)

        continuation.resume(returning: ())
      }
    }
  }

  func stop() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      queue.async { [self] in
        stopInternalOnQueue(notify: true)
        continuation.resume()
      }
    }
  }

  func shutdown() {
    queue.async { [self] in
      isShutdown = true
      stopInternalOnQueue(notify: false)
    }
  }

  // MARK: - Stop & Cleanup

  private func stopInternalOnQueue(notify: Bool) {
    timeoutWork?.cancel()
    timeoutWork = nil

    let wasScanning = isScanning
    isScanning = false
    activeMdnsRunning = false
    activeSubnetRunning = false
    scanId &+= 1

    if let activeBrowser = browser {
      browser = nil
      activeBrowser.stateUpdateHandler = nil
      activeBrowser.browseResultsChangedHandler = nil
      activeBrowser.cancel()
    }

    let resolves = Array(activeResolves.values)
    activeResolves.removeAll()
    for ctx in resolves {
      ctx.cancel()
    }

    pendingTargets = []
    let probes = Array(activeProbes.values)
    activeProbes.removeAll()
    for slot in probes {
      slot.cancel()
    }

    if notify && wasScanning {
      emitScanFinished()
    }
  }

  // MARK: - Event Emission & Deduplication

  private func emitDeviceOnQueue(
    host: String,
    port: Int,
    name: String,
    source: String,
    scanId expectedScanId: UInt64
  ) {
    guard isScanning, scanId == expectedScanId else { return }
    let id = TcpAddress.formatId(host: host, port: port)
    let hasName = !name.isEmpty

    if let hadName = seenDevices[id] {
      // Allow mDNS (with a friendly name) to upgrade an earlier subnet-only hit.
      if hadName || !hasName {
        return
      }
    }
    seenDevices[id] = hasName

    let snapshot = TcpDeviceSnapshot(
      id: id,
      host: host,
      port: port,
      name: name,
      source: source,
      connected: isConnected(id)
    )
    let handler = onDeviceFound
    callbackQueue.async {
      handler(snapshot)
    }
  }

  private func emitScanFinished() {
    let handler = onScanFinished
    callbackQueue.async {
      handler()
    }
  }

  private func emitScanFailed(code: Int, reason: String) {
    if code == TcpConstants.errLocalNetworkPermissionDenied {
      guard !permissionErrorEmitted else { return }
      permissionErrorEmitted = true
    }
    let handler = onScanFailed
    callbackQueue.async {
      handler(code, reason)
    }
  }

  // MARK: - Bonjour mDNS (`NWBrowser` + `dnssd` Resolve)

  private func startMdnsDiscoveryOnQueue(scanId currentScanId: UInt64) -> Bool {
    let descriptor = NWBrowser.Descriptor.bonjour(
      type: TcpConstants.mdnsServiceType,
      domain: nil
    )
    let parameters = NWParameters()
    parameters.includePeerToPeer = false
    let nwBrowser = NWBrowser(for: descriptor, using: parameters)

    nwBrowser.stateUpdateHandler = { [weak self, weak nwBrowser] state in
      guard let self, let nwBrowser, self.browser === nwBrowser, self.scanId == currentScanId else {
        return
      }
      switch state {
      case .waiting(let err):
        if TcpNetworkHelpers.isLocalNetworkDenied(error: err, path: nil) {
          self.emitScanFailed(
            code: TcpConstants.errLocalNetworkPermissionDenied,
            reason: "Local network permission denied for Bonjour printer discovery. "
              + "Enable Local Network access in iOS Settings."
          )
          self.stopMdnsOnlyOnQueue(scanId: currentScanId)
        }

      case .failed(let err):
        if TcpNetworkHelpers.isLocalNetworkDenied(error: err, path: nil) {
          self.emitScanFailed(
            code: TcpConstants.errLocalNetworkPermissionDenied,
            reason: "Local network permission denied for Bonjour printer discovery. "
              + "Enable Local Network access in iOS Settings."
          )
        } else {
          self.emitScanFailed(
            code: TcpConstants.errNoDiscoverySource,
            reason: "mDNS discovery failed: \(err.localizedDescription)"
          )
        }
        self.stopMdnsOnlyOnQueue(scanId: currentScanId)

      default:
        break
      }
    }

    nwBrowser.browseResultsChangedHandler = { [weak self, weak nwBrowser] _, changes in
      guard let self, let nwBrowser, self.browser === nwBrowser,
            self.isScanning, self.scanId == currentScanId
      else {
        return
      }
      for change in changes {
        if case let .added(result) = change,
           case let .service(name, type, domain, _) = result.endpoint
        {
          self.resolveBonjourServiceOnQueue(
            name: name,
            type: type,
            domain: domain,
            scanId: currentScanId
          )
        }
      }
    }

    browser = nwBrowser
    nwBrowser.start(queue: queue)
    return true
  }

  private func stopMdnsOnlyOnQueue(scanId currentScanId: UInt64) {
    guard scanId == currentScanId else { return }
    activeMdnsRunning = false
    if let activeBrowser = browser {
      browser = nil
      activeBrowser.stateUpdateHandler = nil
      activeBrowser.browseResultsChangedHandler = nil
      activeBrowser.cancel()
    }
    if !activeSubnetRunning && isScanning {
      stopInternalOnQueue(notify: true)
    }
  }

  private func resolveBonjourServiceOnQueue(
    name: String,
    type: String,
    domain: String,
    scanId currentScanId: UInt64
  ) {
    let ctx = MdnsResolveContext(
      scanner: self,
      serviceName: name,
      scanId: currentScanId
    )
    let key = ObjectIdentifier(ctx)
    activeResolves[key] = ctx

    let rawContext = Unmanaged.passUnretained(ctx).toOpaque()
    var ref: DNSServiceRef?
    let err = DNSServiceResolve(
      &ref,
      0,
      0,
      name,
      type,
      domain,
      tcpMdnsResolveCallback,
      rawContext
    )

    guard err == kDNSServiceErr_NoError, let serviceRef = ref else {
      activeResolves.removeValue(forKey: key)
      return
    }

    let queueErr = DNSServiceSetDispatchQueue(serviceRef, queue)
    guard queueErr == kDNSServiceErr_NoError else {
      DNSServiceRefDeallocate(serviceRef)
      activeResolves.removeValue(forKey: key)
      return
    }

    ctx.resolveRef = serviceRef

    let timeout = DispatchWorkItem { [weak self, weak ctx] in
      guard let self, let ctx else { return }
      self.handleResolveTimeoutOnQueue(ctx)
    }
    ctx.timeoutWork = timeout
    queue.asyncAfter(
      deadline: .now() + .milliseconds(TcpConstants.mdnsResolveTimeoutMs),
      execute: timeout
    )
  }

  fileprivate func handleResolveReplyOnQueue(
    ctx: MdnsResolveContext,
    hostTarget: String,
    port: Int
  ) {
    guard !ctx.cancelled, isScanning, scanId == ctx.scanId else {
      finishResolveContextOnQueue(ctx)
      return
    }

    // Done with `DNSServiceResolve`; deallocate it before starting `DNSServiceGetAddrInfo`.
    ctx.deallocateResolveRef()

    guard (1...65_535).contains(port) else {
      finishResolveContextOnQueue(ctx)
      return
    }
    ctx.resolvedPort = port

    let rawContext = Unmanaged.passUnretained(ctx).toOpaque()
    var addrRef: DNSServiceRef?
    let protocols = DNSServiceProtocol(kDNSServiceProtocol_IPv4 | kDNSServiceProtocol_IPv6)
    let err = DNSServiceGetAddrInfo(
      &addrRef,
      0,
      0,
      protocols,
      hostTarget,
      tcpMdnsAddrInfoCallback,
      rawContext
    )

    guard err == kDNSServiceErr_NoError, let activeAddrRef = addrRef else {
      finishResolveContextOnQueue(ctx)
      return
    }

    let queueErr = DNSServiceSetDispatchQueue(activeAddrRef, queue)
    guard queueErr == kDNSServiceErr_NoError else {
      DNSServiceRefDeallocate(activeAddrRef)
      finishResolveContextOnQueue(ctx)
      return
    }

    ctx.addrInfoRef = activeAddrRef

    // Give the `DNSServiceGetAddrInfo` phase its own fresh timeout window so slow DNS
    // resolution does not exhaust the budget already spent during `DNSServiceResolve`.
    ctx.timeoutWork?.cancel()
    let addrTimeout = DispatchWorkItem { [weak self, weak ctx] in
      guard let self, let ctx else { return }
      self.handleResolveTimeoutOnQueue(ctx)
    }
    ctx.timeoutWork = addrTimeout
    queue.asyncAfter(
      deadline: .now() + .milliseconds(TcpConstants.mdnsResolveTimeoutMs),
      execute: addrTimeout
    )
  }

  fileprivate func handleAddrInfoReplyOnQueue(
    ctx: MdnsResolveContext,
    address: String,
    isIpv4: Bool,
    moreComing: Bool
  ) {
    guard !ctx.cancelled, isScanning, scanId == ctx.scanId else {
      finishResolveContextOnQueue(ctx)
      return
    }

    if isIpv4 {
      let port = ctx.resolvedPort
      let name = ctx.serviceName
      let expectedScanId = ctx.scanId
      finishResolveContextOnQueue(ctx)
      if (1...65_535).contains(port) {
        emitDeviceOnQueue(
          host: address,
          port: port,
          name: name,
          source: "mdns",
          scanId: expectedScanId
        )
      }
      return
    }

    // Prefer IPv4 (Android parity), but retain the first IPv6 address as fallback.
    if ctx.fallbackIpv6 == nil {
      ctx.fallbackIpv6 = address
    }
    if !moreComing {
      emitFallbackIpv6AndFinishOnQueue(ctx)
    }
  }

  fileprivate func handleAddrInfoErrorOnQueue(ctx: MdnsResolveContext, moreComing: Bool) {
    guard !ctx.cancelled else { return }
    if !moreComing {
      emitFallbackIpv6AndFinishOnQueue(ctx)
    }
  }

  private func handleResolveTimeoutOnQueue(_ ctx: MdnsResolveContext) {
    guard !ctx.cancelled else { return }
    emitFallbackIpv6AndFinishOnQueue(ctx)
  }

  private func emitFallbackIpv6AndFinishOnQueue(_ ctx: MdnsResolveContext) {
    let fallback = ctx.fallbackIpv6
    let port = ctx.resolvedPort
    let name = ctx.serviceName
    let expectedScanId = ctx.scanId
    finishResolveContextOnQueue(ctx)

    if let ipv6 = fallback, !ipv6.isEmpty, (1...65_535).contains(port),
       isScanning, scanId == expectedScanId
    {
      emitDeviceOnQueue(
        host: ipv6,
        port: port,
        name: name,
        source: "mdns",
        scanId: expectedScanId
      )
    }
  }

  fileprivate func finishResolveContextOnQueue(_ ctx: MdnsResolveContext) {
    ctx.cancel()
    activeResolves.removeValue(forKey: ObjectIdentifier(ctx))
  }

  // MARK: - Bounded `/24` IPv4 Subnet Probe

  private func startSubnetProbeOnQueue(
    prefix: String,
    priorityIp: String?,
    ports: [Int],
    probeTimeoutMs: Int,
    scanId currentScanId: UInt64
  ) {
    var targets: [(ip: String, port: Int)] = []
    targets.reserveCapacity(ports.count * 254)
    for port in ports {
      // Probe ownIp first when auto-detected so local host print servers (e.g. Simulator)
      // resolve immediately without waiting behind unrelated /24 probe batches.
      if let priorityIp {
        targets.append((priorityIp, port))
      }
      for octet in 1...254 {
        let ip = "\(prefix).\(octet)"
        if ip != priorityIp {
          targets.append((ip, port))
        }
      }
    }

    pendingTargets = ArraySlice(targets)
    self.probeTimeoutMs = probeTimeoutMs

    pumpSubnetProbesOnQueue(scanId: currentScanId)
  }

  private func pumpSubnetProbesOnQueue(scanId currentScanId: UInt64) {
    guard isScanning, scanId == currentScanId, activeSubnetRunning else { return }

    while activeProbes.count < TcpConstants.subnetPoolSize, let next = pendingTargets.popFirst() {
      launchSingleProbeOnQueue(ip: next.ip, port: next.port, scanId: currentScanId)
    }

    if activeProbes.isEmpty && pendingTargets.isEmpty {
      activeSubnetRunning = false
      if !activeMdnsRunning && isScanning {
        stopInternalOnQueue(notify: true)
      }
    }
  }

  private func launchSingleProbeOnQueue(ip: String, port: Int, scanId currentScanId: UInt64) {
    guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
      return
    }

    let conn = NWConnection(host: NWEndpoint.Host(ip), port: nwPort, using: .tcp)
    let slot = ProbeSlot(connection: conn)
    let slotKey = ObjectIdentifier(slot)
    activeProbes[slotKey] = slot

    let completeSlot: (_ found: Bool, _ permissionDenied: Bool) -> Void = { [weak self, weak slot] found, denied in
      guard let self, let slot, !slot.finished else { return }
      slot.cancel()
      self.activeProbes.removeValue(forKey: ObjectIdentifier(slot))

      guard self.isScanning, self.scanId == currentScanId else { return }

      if denied {
        self.emitScanFailed(
          code: TcpConstants.errLocalNetworkPermissionDenied,
          reason: TcpNetworkHelpers.localNetworkDeniedMessage(action: "scanning the local network")
        )
        self.abortSubnetProbesOnQueue(scanId: currentScanId)
        return
      }

      if found {
        self.emitDeviceOnQueue(
          host: ip,
          port: port,
          name: "",
          source: "subnet",
          scanId: currentScanId
        )
      }

      self.pumpSubnetProbesOnQueue(scanId: currentScanId)
    }

    let timeout = DispatchWorkItem {
      let denied = TcpNetworkHelpers.isLocalNetworkDenied(error: nil, path: conn.currentPath)
      completeSlot(false, denied)
    }
    slot.timeoutWork = timeout
    queue.asyncAfter(deadline: .now() + .milliseconds(probeTimeoutMs), execute: timeout)

    conn.stateUpdateHandler = { state in
      switch state {
      case .ready:
        completeSlot(true, false)

      case .waiting(let err):
        if TcpNetworkHelpers.isLocalNetworkDenied(error: err, path: conn.currentPath) {
          completeSlot(false, true)
        } else if TcpNetworkHelpers.isDefinitiveConnectFailure(error: err, path: conn.currentPath) {
          completeSlot(false, false)
        }

      case .failed(let err):
        let denied = TcpNetworkHelpers.isLocalNetworkDenied(error: err, path: conn.currentPath)
        completeSlot(false, denied)

      case .cancelled:
        completeSlot(false, false)

      default:
        break
      }
    }

    conn.start(queue: queue)
  }

  private func abortSubnetProbesOnQueue(scanId currentScanId: UInt64) {
    guard scanId == currentScanId else { return }
    activeSubnetRunning = false
    pendingTargets = []
    let probes = Array(activeProbes.values)
    activeProbes.removeAll()
    for slot in probes {
      slot.cancel()
    }
    if !activeMdnsRunning && isScanning {
      stopInternalOnQueue(notify: true)
    }
  }
}

// MARK: - Internal Helper Boxes (Confined to `TcpScanner.queue`)

private final class ProbeSlot {
  let connection: NWConnection
  var timeoutWork: DispatchWorkItem?
  var finished = false

  init(connection: NWConnection) {
    self.connection = connection
  }

  func cancel() {
    guard !finished else { return }
    finished = true
    timeoutWork?.cancel()
    timeoutWork = nil
    connection.stateUpdateHandler = nil
    connection.cancel()
  }
}

fileprivate final class MdnsResolveContext {
  weak var scanner: TcpScanner?
  let serviceName: String
  let scanId: UInt64
  var resolvedPort = 0
  var fallbackIpv6: String?
  var resolveRef: DNSServiceRef?
  var addrInfoRef: DNSServiceRef?
  var timeoutWork: DispatchWorkItem?
  var cancelled = false

  init(scanner: TcpScanner, serviceName: String, scanId: UInt64) {
    self.scanner = scanner
    self.serviceName = serviceName
    self.scanId = scanId
  }

  deinit {
    cancel()
  }

  func deallocateResolveRef() {
    if let ref = resolveRef {
      resolveRef = nil
      DNSServiceRefDeallocate(ref)
    }
  }

  func cancel() {
    guard !cancelled else { return }
    cancelled = true
    timeoutWork?.cancel()
    timeoutWork = nil
    deallocateResolveRef()
    if let ref = addrInfoRef {
      addrInfoRef = nil
      DNSServiceRefDeallocate(ref)
    }
  }
}

// MARK: - C DNS-SD Callbacks (Dispatched Exclusively on `TcpScanner.queue`)

private let tcpMdnsResolveCallback: DNSServiceResolveReply = {
  _, _, _, errorCode, _, hostTarget, portBigEndian, _, _, context in
  guard let context else { return }
  let ctx = Unmanaged<MdnsResolveContext>.fromOpaque(context).takeUnretainedValue()
  guard !ctx.cancelled, let scanner = ctx.scanner else { return }

  guard errorCode == kDNSServiceErr_NoError, let hostTarget else {
    scanner.finishResolveContextOnQueue(ctx)
    return
  }

  let host = String(cString: hostTarget)
  let port = Int(UInt16(bigEndian: portBigEndian))
  scanner.handleResolveReplyOnQueue(ctx: ctx, hostTarget: host, port: port)
}

private let tcpMdnsAddrInfoCallback: DNSServiceGetAddrInfoReply = {
  _, flags, _, errorCode, _, address, _, context in
  guard let context else { return }
  let ctx = Unmanaged<MdnsResolveContext>.fromOpaque(context).takeUnretainedValue()
  guard !ctx.cancelled, let scanner = ctx.scanner else { return }

  let moreComing = (flags & DNSServiceFlags(kDNSServiceFlagsMoreComing)) != 0

  guard errorCode == kDNSServiceErr_NoError else {
    scanner.handleAddrInfoErrorOnQueue(ctx: ctx, moreComing: moreComing)
    return
  }

  // Ignore cache-removal callbacks (only process added records).
  guard (flags & DNSServiceFlags(kDNSServiceFlagsAdd)) != 0, let address else {
    return
  }

  let family = address.pointee.sa_family
  if family == UInt8(AF_INET) {
    var ipBuffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
    let ipv4: String? = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sinPtr in
      var sinAddr = sinPtr.pointee.sin_addr
      guard inet_ntop(AF_INET, &sinAddr, &ipBuffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
        return nil
      }
      return String(cString: ipBuffer)
    }
    if let ipv4, !ipv4.isEmpty {
      scanner.handleAddrInfoReplyOnQueue(
        ctx: ctx,
        address: ipv4,
        isIpv4: true,
        moreComing: moreComing
      )
    }
  } else if family == UInt8(AF_INET6) {
    var ipBuffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
    let ipv6: String? = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { sin6Ptr in
      var sin6Addr = sin6Ptr.pointee.sin6_addr
      guard inet_ntop(AF_INET6, &sin6Addr, &ipBuffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
        return nil
      }
      return String(cString: ipBuffer)
    }
    // Skip IPv6 link-local addresses (`fe80::`) unless needed; non-link-local IPv6 is safe as fallback.
    if let ipv6, !ipv6.isEmpty, !ipv6.lowercased().hasPrefix("fe80:") {
      scanner.handleAddrInfoReplyOnQueue(
        ctx: ctx,
        address: ipv6,
        isIpv4: false,
        moreComing: moreComing
      )
    }
  }
}
