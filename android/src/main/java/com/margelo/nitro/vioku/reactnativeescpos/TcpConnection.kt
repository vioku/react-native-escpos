package com.margelo.nitro.vioku.reactnativeescpos

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.Locale
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.min

/**
 * Thread-safe single-printer TCP/IP (raw port 9100) connection wrapper with:
 * - Dedicated single-threaded IO executor so writes to the same printer never interleave
 *   while multiple `TcpConnection` instances can print to different network printers in parallel
 * - Bounded DNS resolution + connect timeout (`InetSocketAddress`), `TCP_NODELAY`, and `SO_KEEPALIVE`
 * - Non-hanging `disconnect()`: closes the socket directly from the caller thread under `closeLock`
 *   to immediately unblock any stalled `OutputStream.write()` or `InputStream.read()`
 * - Serialized two-way `read()` with 20ms multi-packet coalescing bounded by a total deadline
 * - Non-blocking `shutdown()` safe to invoke from `onHostDestroy()`
 */
internal class TcpConnection(
  val id: String,
  val host: String,
  val port: Int,
  val name: String = "",
  val source: String = "direct",
  private val onDisconnected: (conn: TcpConnection) -> Unit
) {
  companion object {
    const val DEFAULT_PORT = 9100
    const val DEFAULT_CONNECT_TIMEOUT_MS = 5_000
    private const val DEFAULT_READ_TIMEOUT_MS = 1_000
    private const val READ_COALESCE_MS = 20
    private const val MAX_READ_COALESCE_TOTAL_MS = 500L
    private const val READ_BUFFER_SIZE = 1024

    /** Writes `data` to `out` with optional chunking/delay and flushes the stream. */
    fun writeChunked(out: OutputStream, data: ByteArray, chunkSize: Int, delayMs: Long): Int {
      val pause = if (delayMs > 0L) delayMs else 0L
      if (chunkSize <= 0 || chunkSize >= data.size) {
        out.write(data)
      } else {
        var offset = 0
        while (offset < data.size) {
          val len = min(chunkSize, data.size - offset)
          out.write(data, offset, len)
          offset += len
          if (pause > 0L && offset < data.size) {
            out.flush()
            try {
              Thread.sleep(pause)
            } catch (e: InterruptedException) {
              Thread.currentThread().interrupt()
              throw IOException("[ESCPOS_ERR:WRITE_FAILED] TCP write interrupted", e)
            }
          }
        }
      }
      out.flush()
      return data.size
    }

    /** Canonical connection ID: lowercase hostname and bracketed IPv6 (`[::1]:9100`). */
    fun formatId(host: String, port: Int): String {
      val clean = host.trim().lowercase(Locale.ROOT)
      val formattedHost = if (clean.contains(':') && !clean.startsWith('[')) {
        "[$clean]"
      } else {
        clean
      }
      return "$formattedHost:$port"
    }

    /** Resolves `host` with a bounded timeout so DNS stalls cannot exceed `timeoutMs`. */
    fun resolveWithTimeout(host: String, timeoutMs: Int): InetAddress {
      val future = CompletableFuture.supplyAsync { InetAddress.getByName(host) }
      return try {
        future.get(timeoutMs.toLong(), TimeUnit.MILLISECONDS)
      } catch (_: TimeoutException) {
        future.cancel(true)
        throw SocketTimeoutException("DNS resolution for $host timed out after ${timeoutMs}ms")
      } catch (e: InterruptedException) {
        future.cancel(true)
        Thread.currentThread().interrupt()
        throw IOException("[ESCPOS_ERR:CONNECTION_FAILED] DNS resolution interrupted", e)
      } catch (e: ExecutionException) {
        val cause = e.cause
        if (cause is IOException) throw cause
        throw IOException("DNS resolution failed for $host: ${cause?.message ?: e.message}", cause ?: e)
      }
    }
  }

  private val ioExecutor = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "escpos-tcp-$id").apply { isDaemon = true }
  }

  private val isShutdown = AtomicBoolean(false)
  private val disconnectedNotified = AtomicBoolean(false)
  private val closeLock = Any()

  @Volatile
  private var socket: Socket? = null

  @Volatile
  private var outputStream: OutputStream? = null

  @Volatile
  private var inputStream: InputStream? = null

  fun isConnected(): Boolean {
    val s = socket
    return !isShutdown.get() && s != null && s.isConnected && !s.isClosed
  }

  private fun <T> submitIo(
    interruptErrorCode: String,
    operationName: String,
    block: () -> T
  ): T {
    if (isShutdown.get()) {
      throw IOException("[ESCPOS_ERR:DISCONNECTED] TCP connection $id is shut down")
    }
    val future = try {
      ioExecutor.submit<T>(block)
    } catch (e: RejectedExecutionException) {
      throw IOException("[ESCPOS_ERR:DISCONNECTED] TCP connection $id is shut down", e)
    }
    return try {
      future.get()
    } catch (e: InterruptedException) {
      future.cancel(true)
      Thread.currentThread().interrupt()
      throw IOException("[ESCPOS_ERR:$interruptErrorCode] $operationName interrupted", e)
    }
  }

  fun connect(timeoutMs: Int, keepAlive: Boolean, noDelay: Boolean) {
    val effectiveTimeout = if (timeoutMs > 0) timeoutMs else DEFAULT_CONNECT_TIMEOUT_MS
    submitIo("CONNECTION_FAILED", "TCP connect") {
      openSocketLocked(effectiveTimeout, keepAlive, noDelay)
    }
  }

  /** Must be called on `ioExecutor`. */
  private fun openSocketLocked(effectiveTimeout: Int, keepAlive: Boolean, noDelay: Boolean) {
    closeInternal(notify = false)
    val candidate = Socket()
    try {
      val startedAt = System.currentTimeMillis()
      val resolvedAddr = resolveWithTimeout(host, effectiveTimeout)
      val remainingMs = (effectiveTimeout - (System.currentTimeMillis() - startedAt))
        .toInt()
        .coerceAtLeast(1)

      candidate.tcpNoDelay = noDelay
      candidate.keepAlive = keepAlive
      candidate.connect(InetSocketAddress(resolvedAddr, port), remainingMs)

      // Acquire streams before publishing state so failure never leaves half-initialized fields.
      val out = candidate.getOutputStream()
      val inp = candidate.getInputStream()

      synchronized(closeLock) {
        if (isShutdown.get()) {
          try {
            candidate.close()
          } catch (_: IOException) {
          }
          throw IOException("[ESCPOS_ERR:DISCONNECTED] TCP connection $id closed during connect")
        }
        socket = candidate
        outputStream = out
        inputStream = inp
        disconnectedNotified.set(false)
      }
    } catch (e: SocketTimeoutException) {
      try {
        candidate.close()
      } catch (_: IOException) {
      }
      throw IOException(
        "[ESCPOS_ERR:CONNECTION_TIMEOUT] Timed out connecting to $host:$port after ${effectiveTimeout}ms",
        e
      )
    } catch (e: SecurityException) {
      try {
        candidate.close()
      } catch (_: IOException) {
      }
      throw SecurityException(
        "[ESCPOS_ERR:PERMISSION_DENIED] Missing INTERNET permission for TCP connection: ${e.message}",
        e
      )
    } catch (e: IOException) {
      try {
        candidate.close()
      } catch (_: IOException) {
      }
      if (e.message?.startsWith("[ESCPOS_ERR:") == true) {
        throw e
      }
      throw IOException(
        "[ESCPOS_ERR:CONNECTION_FAILED] Failed to connect to $host:$port: ${e.message}",
        e
      )
    }
  }

  fun write(data: ByteArray, chunkSize: Int, delayMs: Long): Int {
    return submitIo("WRITE_FAILED", "TCP write") {
      val s = socket
      val out = outputStream
      if (s == null || out == null || !s.isConnected || s.isClosed) {
        throw IOException("[ESCPOS_ERR:DISCONNECTED] TCP printer $id is not connected")
      }
      try {
        writeChunked(out, data, chunkSize, delayMs)
      } catch (e: IOException) {
        closeInternal(notify = true)
        if (e.message?.startsWith("[ESCPOS_ERR:") == true) {
          throw e
        }
        throw IOException("[ESCPOS_ERR:WRITE_FAILED] Failed to write to $id: ${e.message}", e)
      }
    }
  }

  fun read(timeoutMs: Int): ByteArray {
    val waitMs = if (timeoutMs > 0) timeoutMs else DEFAULT_READ_TIMEOUT_MS
    return submitIo("DISCONNECTED", "TCP read") {
      val s = socket
      val input = inputStream
      if (s == null || input == null || !s.isConnected || s.isClosed) {
        throw IOException("[ESCPOS_ERR:DISCONNECTED] TCP printer $id is not connected")
      }

      val out = ByteArrayOutputStream()
      val buf = ByteArray(READ_BUFFER_SIZE)

      try {
        s.soTimeout = waitMs
        val firstCount = input.read(buf)
        if (firstCount < 0) {
          closeInternal(notify = true)
          throw IOException("[ESCPOS_ERR:DISCONNECTED] TCP printer $id closed the connection")
        }
        if (firstCount == 0) {
          return@submitIo ByteArray(0)
        }
        out.write(buf, 0, firstCount)

        // Coalesce trailing packets arriving within 20ms, bounded by a total deadline.
        val coalesceDeadline =
          System.currentTimeMillis() + max(READ_COALESCE_MS.toLong(), min(waitMs.toLong(), MAX_READ_COALESCE_TOTAL_MS))
        while (true) {
          val remaining = coalesceDeadline - System.currentTimeMillis()
          if (remaining <= 0L) break
          s.soTimeout = min(READ_COALESCE_MS, remaining.toInt()).coerceAtLeast(1)
          val count = try {
            input.read(buf)
          } catch (_: SocketTimeoutException) {
            break
          }
          if (count <= 0) break
          out.write(buf, 0, count)
        }

        out.toByteArray()
      } catch (_: SocketTimeoutException) {
        ByteArray(0)
      } catch (e: IOException) {
        closeInternal(notify = true)
        if (e.message?.startsWith("[ESCPOS_ERR:") == true) {
          throw e
        }
        throw IOException("[ESCPOS_ERR:DISCONNECTED] Failed to read from $id: ${e.message}", e)
      } finally {
        try {
          if (!s.isClosed) {
            s.soTimeout = 0
          }
        } catch (_: IOException) {
        }
      }
    }
  }

  /**
   * Immediately closes the underlying socket from the caller thread (unblocking any stalled
   * `OutputStream.write()` or `InputStream.read()`), emits `disconnected` once, and shuts down
   * the dedicated IO executor without hanging indefinitely.
   */
  fun disconnect() {
    isShutdown.set(true)
    closeInternal(notify = true)
    ioExecutor.shutdownNow()
  }

  /** Non-blocking cleanup safe to call from `onHostDestroy()` on the UI thread (no event emit). */
  fun shutdown() {
    isShutdown.set(true)
    closeInternal(notify = false)
    ioExecutor.shutdownNow()
  }

  private fun closeInternal(notify: Boolean) {
    val activeSocket: Socket?
    val activeOut: OutputStream?
    val activeIn: InputStream?
    synchronized(closeLock) {
      activeSocket = socket
      activeOut = outputStream
      activeIn = inputStream
      socket = null
      outputStream = null
      inputStream = null
    }

    // Close the socket first to immediately unblock any in-flight write/read syscall.
    try {
      activeSocket?.close()
    } catch (_: IOException) {
    }
    try {
      activeOut?.close()
    } catch (_: IOException) {
    }
    try {
      activeIn?.close()
    } catch (_: IOException) {
    }

    if (notify && activeSocket != null && disconnectedNotified.compareAndSet(false, true)) {
      onDisconnected(this)
    }
  }
}
