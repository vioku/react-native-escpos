package com.margelo.nitro.vioku.reactnativeescpos

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothSocket
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.min

/**
 * Thread-safe Bluetooth Classic (SPP / RFCOMM) connection manager with:
 * - Connect timeout (prevents Android's 12s+ hanging `BluetoothSocket.connect()`)
 * - Insecure RFCOMM fallback for budget thermal printers
 * - Serialized single-threaded write queue (prevents interleaved receipts)
 * - Chunked write + optional inter-chunk delay (prevents printer buffer overflow)
 */
internal class BluetoothConnection(
  private val onDisconnected: (address: String) -> Unit
) {
  companion object {
    val SPP_UUID: UUID = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")
    private const val DEFAULT_TIMEOUT_MS = 10_000L
    private const val DEFAULT_CHUNK_SIZE = 512
  }

  private val ioExecutor = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "escpos-bt-io").apply { isDaemon = true }
  }
  private val timeoutExecutor: ScheduledExecutorService =
    Executors.newSingleThreadScheduledExecutor { runnable ->
      Thread(runnable, "escpos-bt-timeout").apply { isDaemon = true }
    }

  @Volatile
  private var socket: BluetoothSocket? = null

  @Volatile
  private var outputStream: OutputStream? = null

  @Volatile
  private var inputStream: InputStream? = null

  @Volatile
  private var connectedDevice: BluetoothDevice? = null

  fun currentDevice(): BluetoothDevice? {
    val s = socket
    return if (s != null && s.isConnected) connectedDevice else null
  }

  fun isConnectedTo(address: String): Boolean {
    val dev = currentDevice() ?: return false
    return dev.address.equals(address, ignoreCase = true)
  }

  @SuppressLint("MissingPermission")
  fun connect(
    adapter: BluetoothAdapter,
    device: BluetoothDevice,
    timeoutMs: Long,
    insecure: Boolean,
    autoRetry: Boolean
  ): BluetoothDevice {
    val effectiveTimeout = if (timeoutMs > 0L) timeoutMs else DEFAULT_TIMEOUT_MS
    val future = ioExecutor.submit<BluetoothDevice> {
      closeInternal(notify = false)

      // Always cancel discovery before connecting (Android Bluetooth best practice).
      try {
        if (adapter.isDiscovering) {
          adapter.cancelDiscovery()
        }
      } catch (_: SecurityException) {
        // Ignore if BLUETOOTH_SCAN wasn't granted when only connecting to a paired device.
      }

      val attemptOrder = if (insecure) {
        if (autoRetry) listOf(true, false) else listOf(true)
      } else {
        if (autoRetry) listOf(false, true) else listOf(false)
      }

      var lastError: Throwable? = null
      for (useInsecure in attemptOrder) {
        val candidate = try {
          if (useInsecure) {
            device.createInsecureRfcommSocketToServiceRecord(SPP_UUID)
          } else {
            device.createRfcommSocketToServiceRecord(SPP_UUID)
          }
        } catch (e: IOException) {
          lastError = e
          continue
        }

        val didTimeout = AtomicBoolean(false)
        val timeoutTask = timeoutExecutor.schedule({
          try {
            if (!candidate.isConnected) {
              didTimeout.set(true)
              candidate.close()
            }
          } catch (_: IOException) {
          }
        }, effectiveTimeout, TimeUnit.MILLISECONDS)

        try {
          candidate.connect()
          timeoutTask.cancel(false)
          socket = candidate
          outputStream = candidate.outputStream
          inputStream = candidate.inputStream
          connectedDevice = device
          return@submit device
        } catch (e: IOException) {
          timeoutTask.cancel(false)
          val timedOut = didTimeout.get()
          try {
            candidate.close()
          } catch (_: IOException) {
          }
          if (timedOut) {
            throw IOException(
              "[ESCPOS_ERR:CONNECTION_TIMEOUT] Connection to ${device.address} timed out after ${effectiveTimeout}ms",
              e
            )
          }
          lastError = e
        }
      }

      val msg = lastError?.message ?: "Failed to connect to ${device.address}"
      if (msg.startsWith("[ESCPOS_ERR:")) {
        throw IOException(msg, lastError)
      }
      throw IOException("[ESCPOS_ERR:CONNECTION_FAILED] $msg", lastError)
    }

    return future.get()
  }

  fun write(data: ByteArray, chunkSize: Int, delayMs: Long): Int {
    val future = ioExecutor.submit<Int> {
      val out = outputStream
        ?: throw IOException("[ESCPOS_ERR:DISCONNECTED] Printer is not connected")
      val s = socket
      if (s == null || !s.isConnected) {
        closeInternal(notify = true)
        throw IOException("[ESCPOS_ERR:DISCONNECTED] Printer connection was lost")
      }

      val effectiveChunk = if (chunkSize > 0) chunkSize else DEFAULT_CHUNK_SIZE
      val effectiveDelay = if (delayMs > 0L) delayMs else 0L

      var offset = 0
      try {
        while (offset < data.size) {
          val count = min(effectiveChunk, data.size - offset)
          out.write(data, offset, count)
          out.flush()
          offset += count
          if (effectiveDelay > 0L && offset < data.size) {
            Thread.sleep(effectiveDelay)
          }
        }
        offset
      } catch (e: IOException) {
        closeInternal(notify = true)
        throw IOException("[ESCPOS_ERR:WRITE_FAILED] Failed to write to printer: ${e.message}", e)
      } catch (e: InterruptedException) {
        Thread.currentThread().interrupt()
        throw IOException("[ESCPOS_ERR:WRITE_FAILED] Write interrupted", e)
      }
    }

    return future.get()
  }

  fun read(timeoutMs: Long): ByteArray {
    val future = ioExecutor.submit<ByteArray> {
      val input = inputStream
        ?: throw IOException("[ESCPOS_ERR:DISCONNECTED] Printer is not connected")
      val deadline = System.currentTimeMillis() + if (timeoutMs > 0L) timeoutMs else 1_000L
      val result = ByteArrayOutputStream()
      val buf = ByteArray(256)

      try {
        while (System.currentTimeMillis() < deadline) {
          val available = input.available()
          if (available > 0) {
            val read = input.read(buf, 0, min(buf.size, available))
            if (read > 0) {
              result.write(buf, 0, read)
              // Brief pause to coalesce multi-byte responses, then return.
              Thread.sleep(20)
              if (input.available() == 0) {
                break
              }
            } else if (read < 0) {
              closeInternal(notify = true)
              break
            }
          } else {
            Thread.sleep(15)
          }
        }
        result.toByteArray()
      } catch (e: IOException) {
        closeInternal(notify = true)
        throw IOException("[ESCPOS_ERR:DISCONNECTED] Failed to read from printer: ${e.message}", e)
      } catch (e: InterruptedException) {
        Thread.currentThread().interrupt()
        result.toByteArray()
      }
    }

    return future.get()
  }

  fun disconnect() {
    val future = ioExecutor.submit {
      closeInternal(notify = true)
    }
    future.get()
  }

  fun handleAclDisconnected(address: String) {
    val current = connectedDevice
    if (current != null && current.address.equals(address, ignoreCase = true)) {
      ioExecutor.execute {
        closeInternal(notify = true)
      }
    }
  }

  fun shutdown() {
    ioExecutor.shutdownNow()
    timeoutExecutor.shutdownNow()
    closeInternal(notify = false)
  }

  private fun closeInternal(notify: Boolean) {
    val previousAddress = connectedDevice?.address
    try {
      outputStream?.close()
    } catch (_: IOException) {
    }
    try {
      inputStream?.close()
    } catch (_: IOException) {
    }
    try {
      socket?.close()
    } catch (_: IOException) {
    }
    outputStream = null
    inputStream = null
    socket = null
    connectedDevice = null

    if (notify && previousAddress != null) {
      onDisconnected(previousAddress)
    }
  }
}
