package com.margelo.nitro.vioku.reactnativeescpos

import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager as AndroidUsbManager
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.min

/**
 * Thread-safe single-printer Android USB Host / OTG connection wrapper with:
 * - Dedicated single-threaded IO executor so writes to the same USB printer never interleave
 *   while multiple USB Hub printers can print in parallel
 * - Automatic USB Printer Class (`0x07`) -> bulk OUT endpoint resolution (with optional explicit index)
 * - Chunked `bulkTransfer()` writes capped to 16 KB (safe for Android USBFS kernel buffer)
 * - Serialized two-way `read()` over optional bulk IN endpoint with 20ms coalescing (max 500ms)
 * - Non-hanging `disconnect()` and non-blocking `shutdown()` safe for `onHostDestroy()` / unplug
 */
internal class UsbConnection(
  val id: String,
  val device: UsbDevice,
  private val onDisconnected: (conn: UsbConnection) -> Unit
) {
  companion object {
    const val DEFAULT_WRITE_TIMEOUT_MS = 5_000
    private const val DEFAULT_READ_TIMEOUT_MS = 1_000
    private const val MAX_BULK_TRANSFER_BYTES = 16_384
    private const val READ_COALESCE_MS = 20
    private const val MAX_READ_COALESCE_TOTAL_MS = 500L
    private const val READ_BUFFER_SIZE = 1_024

    fun isPrinterClass(device: UsbDevice): Boolean {
      if (device.deviceClass == UsbConstants.USB_CLASS_PRINTER) {
        return true
      }
      for (i in 0 until device.interfaceCount) {
        if (device.getInterface(i).interfaceClass == UsbConstants.USB_CLASS_PRINTER) {
          return true
        }
      }
      return false
    }

    private fun isExcludedInterfaceClass(cls: Int): Boolean {
      return cls == UsbConstants.USB_CLASS_HID ||
        cls == UsbConstants.USB_CLASS_MASS_STORAGE ||
        cls == UsbConstants.USB_CLASS_HUB ||
        cls == UsbConstants.USB_CLASS_AUDIO ||
        cls == UsbConstants.USB_CLASS_VIDEO ||
        cls == UsbConstants.USB_CLASS_WIRELESS_CONTROLLER ||
        cls == UsbConstants.USB_CLASS_STILL_IMAGE
    }

    /**
     * Heuristic filter for `getDevices({ onlyPrinters: true })`:
     * includes USB Printer Class (`0x07`) devices as well as vendor-specific / CDC-data printers
     * that expose a bulk OUT endpoint, while excluding HID, mass storage, hubs, audio, and video.
     */
    fun isLikelyPrinter(device: UsbDevice): Boolean {
      if (isPrinterClass(device)) {
        return true
      }
      for (i in 0 until device.interfaceCount) {
        val iface = device.getInterface(i)
        if (isExcludedInterfaceClass(iface.interfaceClass)) continue
        if (findBulkEndpoint(iface, UsbConstants.USB_DIR_OUT) != null) {
          return true
        }
      }
      return false
    }

    private fun findBulkEndpoint(iface: UsbInterface, direction: Int): UsbEndpoint? {
      for (i in 0 until iface.endpointCount) {
        val ep = iface.getEndpoint(i)
        if (ep.type == UsbConstants.USB_ENDPOINT_XFER_BULK && ep.direction == direction) {
          return ep
        }
      }
      return null
    }
  }

  private val ioExecutor = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "escpos-usb-${device.deviceId}").apply { isDaemon = true }
  }

  private val isShutdown = AtomicBoolean(false)
  private val disconnectedNotified = AtomicBoolean(false)
  private val closeLock = Any()

  @Volatile
  private var connection: UsbDeviceConnection? = null

  @Volatile
  private var claimedInterface: UsbInterface? = null

  @Volatile
  private var outEndpoint: UsbEndpoint? = null

  @Volatile
  private var inEndpoint: UsbEndpoint? = null

  @Volatile
  private var writeTimeoutMs: Int = DEFAULT_WRITE_TIMEOUT_MS

  fun isConnected(): Boolean {
    return !isShutdown.get() && connection != null && outEndpoint != null
  }

  private fun <T> submitIo(
    interruptErrorCode: String,
    operationName: String,
    block: () -> T
  ): T {
    if (isShutdown.get()) {
      throw IOException("[ESCPOS_ERR:DISCONNECTED] USB connection $id is shut down")
    }
    val future = try {
      ioExecutor.submit<T>(block)
    } catch (e: RejectedExecutionException) {
      throw IOException("[ESCPOS_ERR:DISCONNECTED] USB connection $id is shut down", e)
    }
    return try {
      future.get()
    } catch (e: InterruptedException) {
      future.cancel(true)
      Thread.currentThread().interrupt()
      throw IOException("[ESCPOS_ERR:$interruptErrorCode] $operationName interrupted", e)
    }
  }

  fun open(
    androidUsbManager: AndroidUsbManager,
    interfaceIndex: Int,
    forceClaim: Boolean,
    timeoutMs: Int
  ) {
    val effectiveTimeout = if (timeoutMs > 0) timeoutMs else DEFAULT_WRITE_TIMEOUT_MS
    writeTimeoutMs = effectiveTimeout

    submitIo("CONNECTION_FAILED", "USB connect") {
      closeInternal(notify = false)

      val resolved = resolveInterfaceAndEndpoints(interfaceIndex)
        ?: throw IOException(
          "[ESCPOS_ERR:CONNECTION_FAILED] No writable USB bulk OUT endpoint found on $id"
        )
      val (iface, epOut, epIn) = resolved

      val conn = androidUsbManager.openDevice(device)
        ?: throw IOException(
          "[ESCPOS_ERR:CONNECTION_FAILED] Failed to open USB device $id (permission denied or device busy)"
        )

      val claimed = try {
        conn.claimInterface(iface, forceClaim)
      } catch (e: Throwable) {
        try {
          conn.close()
        } catch (_: Throwable) {
        }
        throw IOException(
          "[ESCPOS_ERR:CONNECTION_FAILED] Failed to claim USB interface on $id: ${e.message}",
          e
        )
      }

      if (!claimed) {
        try {
          conn.close()
        } catch (_: Throwable) {
        }
        throw IOException(
          "[ESCPOS_ERR:CONNECTION_FAILED] Could not claim USB interface ${iface.id} on $id"
        )
      }

      synchronized(closeLock) {
        if (isShutdown.get()) {
          try {
            conn.releaseInterface(iface)
          } catch (_: Throwable) {
          }
          try {
            conn.close()
          } catch (_: Throwable) {
          }
          throw IOException("[ESCPOS_ERR:DISCONNECTED] USB connection $id closed during open")
        }
        connection = conn
        claimedInterface = iface
        outEndpoint = epOut
        inEndpoint = epIn
        disconnectedNotified.set(false)
      }
    }
  }

  private fun resolveInterfaceAndEndpoints(
    explicitIndex: Int
  ): Triple<UsbInterface, UsbEndpoint, UsbEndpoint?>? {
    if (explicitIndex >= 0) {
      if (explicitIndex >= device.interfaceCount) {
        throw IllegalArgumentException(
          "[ESCPOS_ERR:INVALID_ARGUMENT] USB interfaceIndex $explicitIndex out of bounds (count=${device.interfaceCount})"
        )
      }
      val iface = device.getInterface(explicitIndex)
      val epOut = findBulkEndpoint(iface, UsbConstants.USB_DIR_OUT) ?: return null
      val epIn = findBulkEndpoint(iface, UsbConstants.USB_DIR_IN)
      return Triple(iface, epOut, epIn)
    }

    // 1. Prefer USB Printer Class (0x07) interface with a bulk OUT endpoint.
    for (i in 0 until device.interfaceCount) {
      val iface = device.getInterface(i)
      if (iface.interfaceClass == UsbConstants.USB_CLASS_PRINTER) {
        val epOut = findBulkEndpoint(iface, UsbConstants.USB_DIR_OUT)
        if (epOut != null) {
          return Triple(iface, epOut, findBulkEndpoint(iface, UsbConstants.USB_DIR_IN))
        }
      }
    }

    // 2. Fallback: first non-excluded interface with a bulk OUT endpoint (vendor-specific / CDC-data).
    for (i in 0 until device.interfaceCount) {
      val iface = device.getInterface(i)
      if (isExcludedInterfaceClass(iface.interfaceClass)) continue
      val epOut = findBulkEndpoint(iface, UsbConstants.USB_DIR_OUT)
      if (epOut != null) {
        return Triple(iface, epOut, findBulkEndpoint(iface, UsbConstants.USB_DIR_IN))
      }
    }

    return null
  }

  fun write(data: ByteArray, chunkSize: Int, delayMs: Long): Int {
    return submitIo("WRITE_FAILED", "USB write") {
      val conn = connection
      val epOut = outEndpoint
      if (conn == null || epOut == null) {
        throw IOException("[ESCPOS_ERR:DISCONNECTED] USB printer $id is not connected")
      }

      val effectiveChunk = when {
        chunkSize <= 0 -> MAX_BULK_TRANSFER_BYTES
        else -> min(chunkSize, MAX_BULK_TRANSFER_BYTES)
      }.coerceAtLeast(max(epOut.maxPacketSize, 64))
      val pause = if (delayMs > 0L) delayMs else 0L

      var offset = 0
      while (offset < data.size) {
        val len = min(effectiveChunk, data.size - offset)
        val chunk = if (offset == 0 && len == data.size) {
          data
        } else {
          data.copyOfRange(offset, offset + len)
        }

        val transferred = conn.bulkTransfer(epOut, chunk, len, writeTimeoutMs)
        if (transferred < 0) {
          if (isShutdown.get() || connection == null) {
            throw IOException("[ESCPOS_ERR:DISCONNECTED] USB printer $id was disconnected during write")
          }
          closeInternal(notify = true)
          throw IOException(
            "[ESCPOS_ERR:WRITE_FAILED] USB bulkTransfer failed or timed out on $id (transferred=$transferred)"
          )
        }
        if (transferred == 0) {
          if (isShutdown.get() || connection == null) {
            throw IOException("[ESCPOS_ERR:DISCONNECTED] USB printer $id was disconnected during write")
          }
          closeInternal(notify = true)
          throw IOException("[ESCPOS_ERR:WRITE_FAILED] USB bulkTransfer wrote 0 bytes on $id")
        }

        offset += transferred
        if (pause > 0L && offset < data.size) {
          try {
            Thread.sleep(pause)
          } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
            throw IOException("[ESCPOS_ERR:WRITE_FAILED] USB write interrupted", e)
          }
        }
      }

      data.size
    }
  }

  fun read(timeoutMs: Int): ByteArray {
    val waitMs = if (timeoutMs > 0) timeoutMs else DEFAULT_READ_TIMEOUT_MS
    return submitIo("DISCONNECTED", "USB read") {
      val conn = connection
      if (conn == null || outEndpoint == null) {
        throw IOException("[ESCPOS_ERR:DISCONNECTED] USB printer $id is not connected")
      }
      val epIn = inEndpoint ?: return@submitIo ByteArray(0)

      val buf = ByteArray(max(READ_BUFFER_SIZE, epIn.maxPacketSize))
      val firstCount = conn.bulkTransfer(epIn, buf, buf.size, waitMs)
      if (firstCount <= 0) {
        if (isShutdown.get() || connection == null) {
          throw IOException("[ESCPOS_ERR:DISCONNECTED] USB printer $id was disconnected during read")
        }
        return@submitIo ByteArray(0)
      }

      val out = ByteArrayOutputStream()
      out.write(buf, 0, firstCount)

      val coalesceDeadline =
        System.currentTimeMillis() + max(READ_COALESCE_MS.toLong(), min(waitMs.toLong(), MAX_READ_COALESCE_TOTAL_MS))
      while (true) {
        val remaining = coalesceDeadline - System.currentTimeMillis()
        if (remaining <= 0L) break
        val sliceTimeout = min(READ_COALESCE_MS, remaining.toInt()).coerceAtLeast(1)
        val count = conn.bulkTransfer(epIn, buf, buf.size, sliceTimeout)
        if (count <= 0) break
        out.write(buf, 0, count)
      }

      out.toByteArray()
    }
  }

  fun disconnect() {
    isShutdown.set(true)
    closeInternal(notify = true)
    ioExecutor.shutdownNow()
  }

  /** Non-blocking cleanup safe to call from `onHostDestroy()` on the UI thread. */
  fun shutdown() {
    isShutdown.set(true)
    closeInternal(notify = false)
    ioExecutor.shutdownNow()
  }

  private fun closeInternal(notify: Boolean) {
    val activeConn: UsbDeviceConnection?
    val activeIface: UsbInterface?
    synchronized(closeLock) {
      activeConn = connection
      activeIface = claimedInterface
      connection = null
      claimedInterface = null
      outEndpoint = null
      inEndpoint = null
    }

    if (activeConn != null) {
      if (activeIface != null) {
        try {
          activeConn.releaseInterface(activeIface)
        } catch (_: Throwable) {
        }
      }
      try {
        activeConn.close()
      } catch (_: Throwable) {
      }
    }

    if (notify && activeConn != null && disconnectedNotified.compareAndSet(false, true)) {
      onDisconnected(this)
    }
  }
}
