package com.margelo.nitro.vioku.reactnativeescpos

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import java.io.IOException
import java.net.Inet4Address
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * Local-network thermal printer discovery combining:
 * 1. Android `NsdManager` mDNS / DNS-SD (`_pdl-datastream._tcp.`) for raw port-9100 printers
 *    (serialized pre-Android 14 `resolveService` and shared executor on Android 14+)
 * 2. Bounded-concurrency `/24` IPv4 subnet port probing for budget LAN printers without mDNS
 *    (detects active Wi-Fi/Ethernet subnet via `ConnectivityManager` to avoid VPN interfaces)
 */
internal class TcpScanner(
  private val isConnected: (id: String) -> Boolean,
  private val onDeviceFound: (NativeTcpDevice) -> Unit,
  private val onScanFinished: () -> Unit,
  private val onScanFailed: (code: Int, reason: String) -> Unit
) {
  companion object {
    private const val MDNS_SERVICE_TYPE = "_pdl-datastream._tcp."
    private const val DEFAULT_SCAN_TIMEOUT_MS = 5_000L
    private const val DEFAULT_PROBE_TIMEOUT_MS = 300
    private const val MDNS_RESOLVE_TIMEOUT_MS = 2_000L
    private const val SUBNET_POOL_SIZE = 32
    private const val ERR_NO_DISCOVERY_SOURCE = -1
  }

  private val scanLock = Any()
  private val scanning = AtomicBoolean(false)
  private val isShutdown = AtomicBoolean(false)
  private val scanIdCounter = AtomicInteger(0)

  private val timer = Executors.newSingleThreadScheduledExecutor { runnable ->
    Thread(runnable, "escpos-tcp-scan-timer").apply { isDaemon = true }
  }

  /** Shared single-thread executor used to serialize pre-API 34 `NsdManager.resolveService` calls. */
  private val mdnsResolveExecutor = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "escpos-mdns-resolve").apply { isDaemon = true }
  }

  @Volatile
  private var timeoutTask: ScheduledFuture<*>? = null

  @Volatile
  private var subnetPool: ExecutorService? = null

  @Volatile
  private var subnetLatch: CountDownLatch? = null

  @Volatile
  private var activeNsdManager: NsdManager? = null

  @Volatile
  private var activeDiscoveryListener: NsdManager.DiscoveryListener? = null

  @Volatile
  private var activeSubnetRunning = false

  private val seenDevices = ConcurrentHashMap<String, Boolean>()

  fun start(context: Context, options: NativeTcpScanOptions) {
    if (isShutdown.get()) {
      throw IllegalStateException("[ESCPOS_ERR:DISCONNECTED] TCP scanner is shut down")
    }

    val ports = resolveScanPorts(options.ports)
    val timeoutMs = options.timeoutMs.toLong().let {
      if (it > 0L) it else maxOf(DEFAULT_SCAN_TIMEOUT_MS, ports.size * 3_500L)
    }
    val probeTimeoutMs =
      options.probeTimeoutMs.toInt().let { if (it > 0) it else DEFAULT_PROBE_TIMEOUT_MS }

    if (!options.useMdns && !options.useSubnetScan) {
      throw IllegalArgumentException(
        "[ESCPOS_ERR:INVALID_ARGUMENT] At least one of useMdns or useSubnetScan must be true"
      )
    }

    val explicitPrefix = options.subnetPrefix.trim()
    val resolvedPrefix = if (options.useSubnetScan) {
      if (explicitPrefix.isNotEmpty()) {
        validateSubnetPrefix(explicitPrefix)
      } else {
        detectLocalSubnetPrefix(context)
      }
    } else {
      null
    }

    synchronized(scanLock) {
      if (isShutdown.get()) {
        throw IllegalStateException("[ESCPOS_ERR:DISCONNECTED] TCP scanner is shut down")
      }
      stopInternalLocked(notify = false)
      seenDevices.clear()
      val currentScanId = scanIdCounter.incrementAndGet()
      scanning.set(true)

      val willRunSubnet = options.useSubnetScan && resolvedPrefix != null
      activeSubnetRunning = willRunSubnet

      val mdnsStarted = if (options.useMdns) {
        startMdnsDiscoveryLocked(context, currentScanId)
      } else {
        false
      }

      if (willRunSubnet) {
        startSubnetProbeLocked(resolvedPrefix, ports, probeTimeoutMs, timeoutMs, currentScanId, mdnsStarted)
      } else if (!mdnsStarted) {
        scanning.set(false)
        activeSubnetRunning = false
        onScanFailed(
          ERR_NO_DISCOVERY_SOURCE,
          "Unable to detect local IPv4 subnet and mDNS discovery could not start"
        )
        onScanFinished()
        return
      }

      timeoutTask = timer.schedule({
        if (scanIdCounter.get() == currentScanId) {
          stop()
        }
      }, timeoutMs, TimeUnit.MILLISECONDS)
    }
  }

  fun stop() {
    val shouldNotify: Boolean
    synchronized(scanLock) {
      shouldNotify = stopInternalLocked(notify = false)
    }
    if (shouldNotify) {
      onScanFinished()
    }
  }

  fun shutdown() {
    isShutdown.set(true)
    synchronized(scanLock) {
      stopInternalLocked(notify = false)
    }
    timer.shutdownNow()
    mdnsResolveExecutor.shutdownNow()
  }

  /** Must be called while holding `scanLock`. Returns `true` if a scan was active. */
  private fun stopInternalLocked(notify: Boolean): Boolean {
    timeoutTask?.cancel(false)
    timeoutTask = null
    val wasScanning = scanning.getAndSet(false)
    activeSubnetRunning = false

    val pool = subnetPool
    val latch = subnetLatch
    subnetPool = null
    subnetLatch = null
    if (pool != null) {
      val dropped = pool.shutdownNow()
      if (latch != null) {
        repeat(dropped.size) { latch.countDown() }
      }
    }

    val nsd = activeNsdManager
    val listener = activeDiscoveryListener
    activeNsdManager = null
    activeDiscoveryListener = null
    if (nsd != null && listener != null) {
      try {
        nsd.stopServiceDiscovery(listener)
      } catch (_: Throwable) {
      }
    }

    if (notify && wasScanning) {
      onScanFinished()
    }
    return wasScanning
  }

  private fun emitDevice(host: String, port: Int, name: String, source: String, scanId: Int) {
    if (!scanning.get() || scanIdCounter.get() != scanId) return
    val id = TcpConnection.formatId(host, port)
    // Allow mDNS (which carries a friendly name) to update an earlier subnet-only hit.
    val previous = seenDevices.putIfAbsent(id, name.isNotEmpty())
    if (previous != null) {
      if (previous || name.isEmpty()) return
      seenDevices[id] = true
    }
    onDeviceFound(
      NativeTcpDevice(
        id = id,
        host = host,
        port = port.toDouble(),
        name = name,
        source = source,
        connected = isConnected(id)
      )
    )
  }

  private fun startMdnsDiscoveryLocked(context: Context, scanId: Int): Boolean {
    val nsd = context.getSystemService(Context.NSD_SERVICE) as? NsdManager ?: return false
    val listener = object : NsdManager.DiscoveryListener {
      override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
        if (scanIdCounter.get() != scanId) return
        onScanFailed(errorCode, "mDNS start failed (code=$errorCode)")
        // If subnet probing is not running, stop immediately instead of waiting for timeout.
        if (!activeSubnetRunning) {
          stop()
        }
      }

      override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
      override fun onDiscoveryStarted(serviceType: String) {}
      override fun onDiscoveryStopped(serviceType: String) {}

      override fun onServiceFound(serviceInfo: NsdServiceInfo) {
        if (!scanning.get() || scanIdCounter.get() != scanId) return
        resolveNsdService(nsd, serviceInfo, scanId)
      }

      override fun onServiceLost(serviceInfo: NsdServiceInfo) {}
    }

    return try {
      activeNsdManager = nsd
      activeDiscoveryListener = listener
      nsd.discoverServices(MDNS_SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
      true
    } catch (_: Throwable) {
      activeNsdManager = null
      activeDiscoveryListener = null
      false
    }
  }

  @Suppress("DEPRECATION")
  private fun resolveNsdService(nsd: NsdManager, serviceInfo: NsdServiceInfo, scanId: Int) {
    if (isShutdown.get()) return
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
      val resolvedOnce = AtomicBoolean(false)
      val callback = object : NsdManager.ServiceInfoCallback {
        override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {}

        override fun onServiceUpdated(info: NsdServiceInfo) {
          if (resolvedOnce.compareAndSet(false, true)) {
            val host = info.hostAddresses
              .firstOrNull { it is Inet4Address }?.hostAddress
              ?: info.hostAddresses.firstOrNull()?.hostAddress
            if (host != null && info.port in 1..65535) {
              emitDevice(host, info.port, info.serviceName ?: "", "mdns", scanId)
            }
            try {
              nsd.unregisterServiceInfoCallback(this)
            } catch (_: Throwable) {
            }
          }
        }

        override fun onServiceLost() {}
        override fun onServiceInfoCallbackUnregistered() {}
      }
      try {
        nsd.registerServiceInfoCallback(serviceInfo, mdnsResolveExecutor, callback)
      } catch (_: Throwable) {
      }
    } else {
      // Pre-Android 14 `NsdManager.resolveService` only allows one active resolve at a time.
      // Serialize resolves on `mdnsResolveExecutor` using a bounded CountDownLatch.
      try {
        mdnsResolveExecutor.execute {
          if (!scanning.get() || scanIdCounter.get() != scanId || isShutdown.get()) return@execute
          val done = CountDownLatch(1)
          try {
            nsd.resolveService(
              serviceInfo,
              object : NsdManager.ResolveListener {
                override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {
                  done.countDown()
                }

                override fun onServiceResolved(info: NsdServiceInfo) {
                  try {
                    val host = info.host?.hostAddress
                    if (host != null && info.port in 1..65535) {
                      emitDevice(host, info.port, info.serviceName ?: "", "mdns", scanId)
                    }
                  } finally {
                    done.countDown()
                  }
                }
              }
            )
            done.await(MDNS_RESOLVE_TIMEOUT_MS, TimeUnit.MILLISECONDS)
          } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
          } catch (_: Throwable) {
          }
        }
      } catch (_: Throwable) {
      }
    }
  }

  private fun resolveScanPorts(rawPorts: DoubleArray): List<Int> {
    if (rawPorts.isEmpty()) {
      return listOf(TcpConnection.DEFAULT_PORT)
    }
    val unique = LinkedHashSet<Int>(rawPorts.size)
    for (raw in rawPorts) {
      val p = raw.toInt()
      if (p !in 1..65535) {
        throw IllegalArgumentException(
          "[ESCPOS_ERR:INVALID_ARGUMENT] Invalid TCP scan port (expected 1–65535): $p"
        )
      }
      unique.add(p)
    }
    return unique.toList()
  }

  private fun startSubnetProbeLocked(
    prefix: String,
    ports: List<Int>,
    probeTimeoutMs: Int,
    scanTimeoutMs: Long,
    scanId: Int,
    mdnsRunning: Boolean
  ) {
    val pool = Executors.newFixedThreadPool(SUBNET_POOL_SIZE) { r ->
      Thread(r, "escpos-tcp-probe").apply { isDaemon = true }
    }
    val latch = CountDownLatch(254 * ports.size)
    subnetPool = pool
    subnetLatch = latch

    for (port in ports) {
      for (hostOctet in 1..254) {
        val ip = "$prefix.$hostOctet"
        try {
          pool.execute {
            try {
              if (!scanning.get() || scanIdCounter.get() != scanId || Thread.currentThread().isInterrupted) {
                return@execute
              }
              Socket().use { s ->
                s.connect(InetSocketAddress(ip, port), probeTimeoutMs)
              }
              emitDevice(ip, port, "", "subnet", scanId)
            } catch (_: IOException) {
              // Host unreachable or port closed — expected for non-printer IPs.
            } finally {
              latch.countDown()
            }
          }
        } catch (_: Throwable) {
          latch.countDown()
        }
      }
    }

    // Wait on a dedicated daemon thread (never block the single-threaded scan timer)
    // so if mDNS is not active we finish promptly once all 254 probes complete.
    if (!mdnsRunning) {
      Thread({
        try {
          latch.await(scanTimeoutMs, TimeUnit.MILLISECONDS)
          if (scanIdCounter.get() == scanId) {
            stop()
          }
        } catch (_: InterruptedException) {
          Thread.currentThread().interrupt()
        }
      }, "escpos-tcp-probe-wait-$scanId").apply {
        isDaemon = true
        start()
      }
    }
  }

  private fun validateSubnetPrefix(prefix: String): String {
    val parts = prefix.split('.')
    if (parts.size != 3 || parts.any { it.toIntOrNull() !in 0..255 }) {
      throw IllegalArgumentException(
        "[ESCPOS_ERR:INVALID_ARGUMENT] Invalid IPv4 subnetPrefix (expected e.g. \"192.168.1\"): $prefix"
      )
    }
    return prefix
  }

  private fun detectLocalSubnetPrefix(context: Context): String? {
    // 1. Prefer active Wi-Fi or Ethernet interface via ConnectivityManager (avoids VPN tunnels).
    try {
      val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
      if (cm != null) {
        val activeNetwork = cm.activeNetwork
        val caps = if (activeNetwork != null) cm.getNetworkCapabilities(activeNetwork) else null
        val isLan = caps != null && (
          caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
          )
        if (isLan && activeNetwork != null) {
          val linkProps = cm.getLinkProperties(activeNetwork)
          val ipv4 = linkProps?.linkAddresses
            ?.map { it.address }
            ?.firstOrNull { it is Inet4Address && !it.isLoopbackAddress && it.isSiteLocalAddress }
            ?.hostAddress
          if (ipv4 != null) {
            val lastDot = ipv4.lastIndexOf('.')
            if (lastDot > 0) return ipv4.substring(0, lastDot)
          }
        }
      }
    } catch (_: Throwable) {
      // Fall back to NetworkInterface enumeration below.
    }

    // 2. Fallback: inspect local IPv4 network interfaces.
    return try {
      val interfaces = NetworkInterface.getNetworkInterfaces() ?: return null
      while (interfaces.hasMoreElements()) {
        val nif = interfaces.nextElement()
        if (!nif.isUp || nif.isLoopback || nif.isVirtual) continue
        val addrs = nif.inetAddresses
        while (addrs.hasMoreElements()) {
          val addr = addrs.nextElement()
          if (addr is Inet4Address && !addr.isLoopbackAddress && addr.isSiteLocalAddress) {
            val host = addr.hostAddress ?: continue
            val lastDot = host.lastIndexOf('.')
            if (lastDot > 0) {
              return host.substring(0, lastDot)
            }
          }
        }
      }
      null
    } catch (_: Throwable) {
      null
    }
  }
}
