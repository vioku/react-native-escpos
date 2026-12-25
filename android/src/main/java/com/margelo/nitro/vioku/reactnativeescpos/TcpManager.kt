package com.margelo.nitro.vioku.reactnativeescpos

import com.facebook.proguard.annotations.DoNotStrip
import com.facebook.react.bridge.LifecycleEventListener
import com.facebook.react.bridge.ReactApplicationContext
import com.margelo.nitro.NitroModules
import com.margelo.nitro.core.ArrayBuffer
import com.margelo.nitro.core.Promise
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

@DoNotStrip
class TcpManager : HybridTcpManagerSpec() {
  private val connections = ConcurrentHashMap<String, TcpConnection>()
  /** Fixed-size striped locks (bounded memory, safe against concurrent connect() per id). */
  private val connectLocks = Array(16) { Any() }
  private val discoveredMetadata = ConcurrentHashMap<String, Pair<String, String>>()

  private val deviceFoundListeners = CopyOnWriteArrayList<(NativeTcpDevice) -> Unit>()
  private val scanFinishedListeners = CopyOnWriteArrayList<() -> Unit>()
  private val scanFailedListeners = CopyOnWriteArrayList<(Double, String) -> Unit>()
  private val connectedListeners = CopyOnWriteArrayList<(NativeTcpDevice) -> Unit>()
  private val disconnectedListeners = CopyOnWriteArrayList<(String, String, Double) -> Unit>()
  private val connectionFailedListeners =
    CopyOnWriteArrayList<(String, String, Double, String) -> Unit>()

  private val lifecycleRegistered = AtomicBoolean(false)
  private val isShutdown = AtomicBoolean(false)

  private val sendWatchdog = Executors.newSingleThreadScheduledExecutor { runnable ->
    Thread(runnable, "escpos-tcp-send-watchdog").apply { isDaemon = true }
  }

  private val scanner = TcpScanner(
    isConnected = { id -> connections[id]?.isConnected() == true },
    onDeviceFound = { dev ->
      if (dev.name.isNotEmpty() || !discoveredMetadata.containsKey(dev.id)) {
        discoveredMetadata[dev.id] = dev.name to dev.source
      }
      deviceFoundListeners.forEach { it(dev) }
    },
    onScanFinished = { scanFinishedListeners.forEach { it() } },
    onScanFailed = { code, reason -> scanFailedListeners.forEach { it(code.toDouble(), reason) } }
  )

  private val lifecycleListener = object : LifecycleEventListener {
    override fun onHostResume() {}
    override fun onHostPause() {}
    override fun onHostDestroy() {
      cleanup()
    }
  }

  private fun requireContext(): ReactApplicationContext {
    if (isShutdown.get()) {
      throw IllegalStateException("[ESCPOS_ERR:DISCONNECTED] TcpManager is shut down")
    }
    val ctx = NitroModules.applicationContext
      ?: throw IllegalStateException(
        "[ESCPOS_ERR:INTERNAL_ERROR] ReactApplicationContext is not initialized"
      )
    ensureRegistered(ctx)
    return ctx
  }

  private fun ensureRegistered(context: ReactApplicationContext) {
    if (lifecycleRegistered.compareAndSet(false, true)) {
      context.addLifecycleEventListener(lifecycleListener)
    }
  }

  private fun cleanup() {
    isShutdown.set(true)
    scanner.shutdown()
    sendWatchdog.shutdownNow()
    val ctx = NitroModules.applicationContext
    if (ctx != null && lifecycleRegistered.compareAndSet(true, false)) {
      try {
        ctx.removeLifecycleEventListener(lifecycleListener)
      } catch (_: Throwable) {
      }
    }
    val snapshot = connections.values.toList()
    connections.clear()
    discoveredMetadata.clear()
    for (conn in snapshot) {
      conn.shutdown()
    }
  }

  private fun normalizeHostAndPort(host: String, rawPort: Double): Pair<String, Int> {
    val raw = host.trim()
    val trimmedHost = if (raw.startsWith('[') && raw.endsWith(']') && raw.length > 2) {
      raw.substring(1, raw.length - 1).trim()
    } else {
      raw
    }
    if (trimmedHost.isEmpty()) {
      throw IllegalArgumentException("[ESCPOS_ERR:INVALID_ARGUMENT] TCP host must not be empty")
    }
    val port = rawPort.toInt()
    if (port !in 1..65535) {
      throw IllegalArgumentException(
        "[ESCPOS_ERR:INVALID_ARGUMENT] Invalid TCP port (expected 1–65535): $port"
      )
    }
    return trimmedHost to port
  }

  private fun unwrapExecutionError(err: Throwable): Throwable {
    var current: Throwable = err
    while (current is ExecutionException && current.cause != null) {
      current = current.cause!!
    }
    return current
  }

  override fun connect(
    host: String,
    options: NativeTcpConnectOptions
  ): Promise<NativeTcpDevice> {
    return Promise.async {
      requireContext()
      val (normalizedHost, port) = normalizeHostAndPort(host, options.port)
      val id = TcpConnection.formatId(normalizedHost, port)
      val lock = connectLocks[(id.hashCode() and 0x7fffffff) % connectLocks.size]

      synchronized(lock) {
        if (isShutdown.get()) {
          throw IllegalStateException("[ESCPOS_ERR:DISCONNECTED] TcpManager is shut down")
        }

        // Replace any existing connection for the same host:port and emit `disconnected` for it.
        connections.remove(id)?.disconnect()

        val meta = discoveredMetadata[id]
        val conn = TcpConnection(
          id = id,
          host = normalizedHost,
          port = port,
          name = meta?.first ?: "",
          source = meta?.second ?: "direct"
        ) { closedConn ->
          // Instance-identity remove prevents an old connection callback from removing a newer one.
          connections.remove(closedConn.id, closedConn)
          disconnectedListeners.forEach {
            it(closedConn.id, closedConn.host, closedConn.port.toDouble())
          }
        }

        try {
          conn.connect(
            timeoutMs = options.timeoutMs.toInt(),
            keepAlive = options.keepAlive,
            noDelay = options.noDelay
          )
          if (isShutdown.get()) {
            conn.shutdown()
            throw IllegalStateException("[ESCPOS_ERR:DISCONNECTED] TcpManager is shut down")
          }
          connections[id] = conn
          val device = NativeTcpDevice(
            id = id,
            host = normalizedHost,
            port = port.toDouble(),
            name = conn.name,
            source = conn.source,
            connected = true
          )
          connectedListeners.forEach { it(device) }
          device
        } catch (e: Throwable) {
          conn.shutdown()
          val cause = unwrapExecutionError(e)
          connectionFailedListeners.forEach {
            it(id, normalizedHost, port.toDouble(), cause.message ?: "TCP connection failed")
          }
          throw cause
        }
      }
    }
  }

  override fun disconnect(connectionId: String): Promise<Unit> {
    return Promise.async {
      val trimmed = connectionId.trim()
      if (trimmed.isEmpty()) {
        val snapshot = connections.values.toList()
        connections.clear()
        for (conn in snapshot) {
          conn.disconnect()
        }
      } else {
        connections.remove(trimmed)?.disconnect()
      }
    }
  }

  override fun getConnectedDevices(): Promise<Array<NativeTcpDevice>> {
    return Promise.async {
      connections.values
        .filter { it.isConnected() }
        .map { conn ->
          NativeTcpDevice(
            id = conn.id,
            host = conn.host,
            port = conn.port.toDouble(),
            name = conn.name,
            source = conn.source,
            connected = true
          )
        }
        .toTypedArray()
    }
  }

  override fun ping(host: String, options: NativeTcpConnectOptions): Promise<Boolean> {
    return Promise.async {
      val (normalizedHost, port) = normalizeHostAndPort(host, options.port)
      val timeoutMs = options.timeoutMs.toInt().let {
        if (it > 0) it else TcpConnection.DEFAULT_CONNECT_TIMEOUT_MS
      }
      try {
        val startedAt = System.currentTimeMillis()
        val resolvedAddr = TcpConnection.resolveWithTimeout(normalizedHost, timeoutMs)
        val remainingMs = (timeoutMs - (System.currentTimeMillis() - startedAt))
          .toInt()
          .coerceAtLeast(1)
        Socket().use { s ->
          s.connect(InetSocketAddress(resolvedAddr, port), remainingMs)
        }
        true
      } catch (e: SecurityException) {
        throw SecurityException(
          "[ESCPOS_ERR:PERMISSION_DENIED] Missing INTERNET permission for TCP ping: ${e.message}",
          e
        )
      } catch (_: IOException) {
        false
      }
    }
  }

  override fun write(
    connectionId: String,
    data: ArrayBuffer,
    options: NativeWriteOptions
  ): Promise<Double> {
    // Copy JS-backed ArrayBuffer synchronously on JS thread before dispatching to IO executor.
    val bytes = data.toByteArray()
    val chunkSize = options.chunkSize.toInt()
    val delayMs = options.delayMs.toLong()
    val id = connectionId.trim()
    return Promise.async {
      val conn = connections[id]
        ?: throw IOException("[ESCPOS_ERR:DISCONNECTED] TCP printer $id is not connected")
      try {
        conn.write(bytes, chunkSize, delayMs).toDouble()
      } catch (e: Throwable) {
        throw unwrapExecutionError(e)
      }
    }
  }

  override fun send(
    host: String,
    data: ArrayBuffer,
    connectOptions: NativeTcpConnectOptions,
    writeOptions: NativeWriteOptions
  ): Promise<Double> {
    // Copy JS-backed ArrayBuffer synchronously on JS thread before dispatching to worker thread.
    val bytes = data.toByteArray()
    val chunkSize = writeOptions.chunkSize.toInt()
    val delayMs = writeOptions.delayMs.toLong()
    return Promise.async {
      requireContext()
      val (normalizedHost, port) = normalizeHostAndPort(host, connectOptions.port)
      val effectiveTimeout = connectOptions.timeoutMs.toInt().let {
        if (it > 0) it else TcpConnection.DEFAULT_CONNECT_TIMEOUT_MS
      }
      val socket = Socket()
      try {
        // Phase 1: DNS resolution + TCP connect
        val out = try {
          val startedAt = System.currentTimeMillis()
          val resolvedAddr = TcpConnection.resolveWithTimeout(normalizedHost, effectiveTimeout)
          val remainingMs = (effectiveTimeout - (System.currentTimeMillis() - startedAt))
            .toInt()
            .coerceAtLeast(1)

          socket.tcpNoDelay = connectOptions.noDelay
          socket.keepAlive = connectOptions.keepAlive
          socket.connect(InetSocketAddress(resolvedAddr, port), remainingMs)
          socket.getOutputStream()
        } catch (e: SocketTimeoutException) {
          throw IOException(
            "[ESCPOS_ERR:CONNECTION_TIMEOUT] Timed out connecting to $normalizedHost:$port after ${effectiveTimeout}ms",
            e
          )
        } catch (e: SecurityException) {
          throw SecurityException(
            "[ESCPOS_ERR:PERMISSION_DENIED] Missing INTERNET permission for TCP send: ${e.message}",
            e
          )
        } catch (e: IOException) {
          if (e.message?.startsWith("[ESCPOS_ERR:") == true) {
            throw e
          }
          throw IOException(
            "[ESCPOS_ERR:CONNECTION_FAILED] Failed to connect to $normalizedHost:$port: ${e.message}",
            e
          )
        }

        // Phase 2: Write payload with a bounded watchdog timeout so stalled peers cannot hang forever.
        // Scale minimum budget with payload size / inter-chunk delay so large raster receipts do not time out prematurely.
        val chunkCount = if (chunkSize > 0) (bytes.size / chunkSize) + 1L else 0L
        val safeDelayMs = delayMs.coerceIn(0L, 60_000L)
        val estimatedChunkDelayMs = if (chunkCount > 0L && safeDelayMs > 0L) {
          (chunkCount.coerceAtMost(10_000L) * safeDelayMs).coerceAtMost(600_000L)
        } else {
          0L
        }
        val baseWriteTimeoutMs = maxOf(effectiveTimeout.toLong().coerceAtMost(300_000L) * 2L, 10_000L)
        val writeTimeoutMs = (baseWriteTimeoutMs + estimatedChunkDelayMs).coerceAtMost(600_000L)
        val writeTimedOut = AtomicBoolean(false)
        val watchdogTask = try {
          sendWatchdog.schedule({
            writeTimedOut.set(true)
            try {
              socket.close()
            } catch (_: IOException) {
            }
          }, writeTimeoutMs, TimeUnit.MILLISECONDS)
        } catch (_: java.util.concurrent.RejectedExecutionException) {
          null
        }

        try {
          TcpConnection.writeChunked(out, bytes, chunkSize, delayMs).toDouble()
        } catch (e: IOException) {
          if (writeTimedOut.get()) {
            throw IOException(
              "[ESCPOS_ERR:WRITE_FAILED] Timed out writing TCP print job to $normalizedHost:$port after ${writeTimeoutMs}ms",
              e
            )
          }
          if (e.message?.startsWith("[ESCPOS_ERR:") == true) {
            throw e
          }
          throw IOException(
            "[ESCPOS_ERR:WRITE_FAILED] Failed to write TCP print job to $normalizedHost:$port: ${e.message}",
            e
          )
        } finally {
          watchdogTask?.cancel(false)
        }
      } finally {
        try {
          socket.close()
        } catch (_: IOException) {
        }
      }
    }
  }

  override fun read(connectionId: String, timeoutMs: Double): Promise<ArrayBuffer> {
    val timeout = timeoutMs.toInt()
    val id = connectionId.trim()
    return Promise.async {
      val conn = connections[id]
        ?: throw IOException("[ESCPOS_ERR:DISCONNECTED] TCP printer $id is not connected")
      try {
        val bytes = conn.read(timeout)
        ArrayBuffer.copy(bytes)
      } catch (e: Throwable) {
        throw unwrapExecutionError(e)
      }
    }
  }

  override fun startScan(options: NativeTcpScanOptions): Promise<Unit> {
    return Promise.async {
      val ctx = requireContext()
      discoveredMetadata.clear()
      scanner.start(ctx, options)
    }
  }

  override fun stopScan(): Promise<Unit> {
    return Promise.async {
      scanner.stop()
    }
  }

  override fun onDeviceFound(callback: (device: NativeTcpDevice) -> Unit): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    deviceFoundListeners.add(callback)
    return { deviceFoundListeners.remove(callback) }
  }

  override fun onScanFinished(callback: () -> Unit): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    scanFinishedListeners.add(callback)
    return { scanFinishedListeners.remove(callback) }
  }

  override fun onScanFailed(callback: (code: Double, reason: String) -> Unit): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    scanFailedListeners.add(callback)
    return { scanFailedListeners.remove(callback) }
  }

  override fun onConnected(callback: (device: NativeTcpDevice) -> Unit): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    connectedListeners.add(callback)
    return { connectedListeners.remove(callback) }
  }

  override fun onDisconnected(
    callback: (id: String, host: String, port: Double) -> Unit
  ): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    disconnectedListeners.add(callback)
    return { disconnectedListeners.remove(callback) }
  }

  override fun onConnectionFailed(
    callback: (id: String, host: String, port: Double, reason: String) -> Unit
  ): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    connectionFailedListeners.add(callback)
    return { connectionFailedListeners.remove(callback) }
  }
}
