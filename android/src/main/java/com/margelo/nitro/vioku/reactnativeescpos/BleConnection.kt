package com.margelo.nitro.vioku.reactnativeescpos

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothProfile
import android.content.Context
import android.os.Build
import java.io.IOException
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.max
import kotlin.math.min

/**
 * Thread-safe Android BLE (GATT) thermal printer connection manager with:
 * - Explicit connect + service discovery timeout and optional retry on Android GATT status 133
 * - Strict GATT instance identity guards to prevent stale callbacks completing newer attempts
 * - Post-discovery ATT MTU negotiation with safe payload sizing (`mtu - 3`, minimum 20 bytes)
 * - Auto-discovery of common thermal printer GATT write/notify characteristics (with manual override)
 * - Serialized single-in-flight GATT write queue with generation tracking (API 24–36)
 * - Awaited CCCD descriptor write before returning from `connect()`
 * - Two-way `read()` with 20ms multi-notification coalescing
 * - Non-blocking `shutdown()` safe to call from `onHostDestroy()`
 */
internal class BleConnection(
  private val onDisconnected: (address: String) -> Unit
) {
  companion object {
    private const val DEFAULT_TIMEOUT_MS = 10_000L
    private const val WRITE_CHUNK_TIMEOUT_MS = 5_000L
    private const val MTU_TIMEOUT_MS = 3_000L
    private const val DESCRIPTOR_TIMEOUT_MS = 2_000L
    private const val READ_COALESCE_MS = 20L
    private const val MAX_READ_COALESCE_TOTAL_MS = 500L
    private const val DEFAULT_MTU = 23
    private const val MAX_ATT_MTU = 517
    private const val ATT_HEADER_BYTES = 3
    private const val MIN_BLE_PAYLOAD = 20
    private const val GATT_ERROR_133 = 133
    private const val READ_QUEUE_CAPACITY = 256

    private const val BLE_BASE_UUID_SUFFIX = "-0000-1000-8000-00805f9b34fb"
    private val SHORT_HEX_RE = Regex("^[0-9a-fA-F]{4}$|^[0-9a-fA-F]{8}$")

    /**
     * Parses a 16-bit (`4 hex`), 32-bit (`8 hex`), or full 128-bit BLE UUID into [UUID],
     * expanding short forms with the Bluetooth SIG Base UUID for Android/iOS parity.
     */
    internal fun parseBleUuid(raw: String, fieldName: String): UUID {
      val trimmed = raw.trim()
      val expanded = when {
        trimmed.length == 4 && SHORT_HEX_RE.matches(trimmed) ->
          "0000${trimmed.lowercase()}$BLE_BASE_UUID_SUFFIX"
        trimmed.length == 8 && SHORT_HEX_RE.matches(trimmed) ->
          "${trimmed.lowercase()}$BLE_BASE_UUID_SUFFIX"
        else -> trimmed
      }
      return try {
        UUID.fromString(expanded)
      } catch (_: IllegalArgumentException) {
        throw IllegalArgumentException(
          "[ESCPOS_ERR:INVALID_ARGUMENT] Invalid BLE UUID for $fieldName: $raw"
        )
      }
    }

    private val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805F9B34FB")
    private val EXCLUDED_SYSTEM_SERVICES: Set<UUID> = setOf(
      UUID.fromString("00001800-0000-1000-8000-00805F9B34FB"), // Generic Access
      UUID.fromString("00001801-0000-1000-8000-00805F9B34FB"), // Generic Attribute
      UUID.fromString("0000180A-0000-1000-8000-00805F9B34FB"), // Device Information
      UUID.fromString("0000180F-0000-1000-8000-00805F9B34FB"), // Battery Service
    )

    /** Well-known thermal printer BLE service UUIDs in preference order (matching iOS). */
    private val KNOWN_SERVICE_UUIDS: List<UUID> = listOf(
      UUID.fromString("000018F0-0000-1000-8000-00805F9B34FB"),
      UUID.fromString("0000FFF0-0000-1000-8000-00805F9B34FB"),
      UUID.fromString("49535343-FE7D-4AE5-8FA9-9FAFD205E455"),
      UUID.fromString("E7810A71-73AE-499D-8C15-FAA9AEF0C3F2"),
      UUID.fromString("0000AE30-0000-1000-8000-00805F9B34FB"),
      UUID.fromString("0000FFE0-0000-1000-8000-00805F9B34FB"),
      UUID.fromString("6E400001-B5A3-F393-E0A9-E50E24DCCA9E"),
    )

    /** Well-known thermal printer BLE write characteristic UUIDs in preference order (matching iOS). */
    private val KNOWN_WRITE_CHAR_UUIDS: List<UUID> = listOf(
      UUID.fromString("00002AF1-0000-1000-8000-00805F9B34FB"),
      UUID.fromString("0000FFF2-0000-1000-8000-00805F9B34FB"),
      UUID.fromString("49535343-8841-43F4-A8D4-ECBE34729BB3"),
      UUID.fromString("BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"),
      UUID.fromString("0000AE01-0000-1000-8000-00805F9B34FB"),
      UUID.fromString("0000FFE1-0000-1000-8000-00805F9B34FB"),
      UUID.fromString("6E400002-B5A3-F393-E0A9-E50E24DCCA9E"),
    )
  }

  private val ioExecutor = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "escpos-ble-io").apply { isDaemon = true }
  }

  private val isShutdown = AtomicBoolean(false)
  private val closeLock = Any()

  @Volatile
  private var gatt: BluetoothGatt? = null

  @Volatile
  private var connectedDevice: BluetoothDevice? = null

  @Volatile
  private var writeCharacteristic: BluetoothGattCharacteristic? = null

  @Volatile
  private var negotiatedMtu: Int = DEFAULT_MTU

  private val pendingConnect = AtomicReference<CompletableFuture<Unit>?>(null)
  private val pendingServices = AtomicReference<CompletableFuture<Unit>?>(null)
  private val pendingMtu = AtomicReference<CompletableFuture<Int>?>(null)
  private val pendingDescriptorWrite = AtomicReference<CompletableFuture<Int>?>(null)
  private val pendingWrite = AtomicReference<CompletableFuture<Int>?>(null)

  private val readQueue = ArrayBlockingQueue<ByteArray>(READ_QUEUE_CAPACITY)

  fun currentDevice(): BluetoothDevice? {
    return if (gatt != null && writeCharacteristic != null) connectedDevice else null
  }

  fun isConnectedTo(address: String): Boolean {
    val dev = currentDevice() ?: return false
    return dev.address.equals(address, ignoreCase = true)
  }

  fun currentMtu(): Int = negotiatedMtu

  private val gattCallback = object : BluetoothGattCallback() {
    @SuppressLint("MissingPermission")
    override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
      if (gatt !== g) {
        // Always close stale/orphaned GATT instances (even if late CONNECTED arrives).
        try {
          g.disconnect()
        } catch (_: Throwable) {
        }
        try {
          g.close()
        } catch (_: Throwable) {
        }
        return
      }

      if (newState == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
        pendingConnect.getAndSet(null)?.complete(Unit)
        return
      }

      if (newState == BluetoothProfile.STATE_DISCONNECTED) {
        val connectFuture = pendingConnect.getAndSet(null)
        if (connectFuture != null) {
          connectFuture.completeExceptionally(GattStatusException(status))
          return
        }

        // Unexpected disconnect after connection was established.
        val addr = g.device?.address
        failPendingOperations(
          IOException("[ESCPOS_ERR:DISCONNECTED] BLE printer disconnected (status=$status)")
        )
        closeInternal(notify = false)
        if (addr != null) {
          onDisconnected(addr)
        }
      }
    }

    override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
      if (gatt !== g) return
      val future = pendingServices.getAndSet(null) ?: return
      if (status == BluetoothGatt.GATT_SUCCESS) {
        future.complete(Unit)
      } else {
        future.completeExceptionally(
          IOException("[ESCPOS_ERR:CONNECTION_FAILED] BLE service discovery failed (status=$status)")
        )
      }
    }

    override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) {
      if (gatt !== g) return
      if (status == BluetoothGatt.GATT_SUCCESS && mtu >= DEFAULT_MTU) {
        negotiatedMtu = mtu
      }
      pendingMtu.getAndSet(null)?.complete(negotiatedMtu)
    }

    override fun onDescriptorWrite(
      g: BluetoothGatt,
      descriptor: BluetoothGattDescriptor,
      status: Int
    ) {
      if (gatt !== g) return
      pendingDescriptorWrite.getAndSet(null)?.complete(status)
    }

    override fun onCharacteristicWrite(
      g: BluetoothGatt,
      characteristic: BluetoothGattCharacteristic,
      status: Int
    ) {
      if (gatt !== g) return
      pendingWrite.getAndSet(null)?.complete(status)
    }

    @Deprecated("Deprecated in Android 13 (API 33)")
    @Suppress("DEPRECATION")
    override fun onCharacteristicChanged(
      g: BluetoothGatt,
      characteristic: BluetoothGattCharacteristic
    ) {
      if (gatt !== g) return
      if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
        val bytes = characteristic.value ?: return
        enqueueIncoming(bytes.copyOf())
      }
    }

    override fun onCharacteristicChanged(
      g: BluetoothGatt,
      characteristic: BluetoothGattCharacteristic,
      value: ByteArray
    ) {
      if (gatt !== g) return
      enqueueIncoming(value.copyOf())
    }
  }

  private fun enqueueIncoming(bytes: ByteArray) {
    if (bytes.isEmpty()) return
    if (!readQueue.offer(bytes)) {
      readQueue.poll()
      readQueue.offer(bytes)
    }
  }

  private fun <T> submitIo(
    interruptErrorCode: String,
    operationName: String,
    block: () -> T
  ): T {
    if (isShutdown.get()) {
      throw IOException("[ESCPOS_ERR:DISCONNECTED] BLE manager is shut down")
    }
    val future = try {
      ioExecutor.submit<T>(block)
    } catch (e: RejectedExecutionException) {
      throw IOException("[ESCPOS_ERR:DISCONNECTED] BLE manager is shut down", e)
    }
    return try {
      future.get()
    } catch (e: InterruptedException) {
      future.cancel(true)
      Thread.currentThread().interrupt()
      throw IOException("[ESCPOS_ERR:$interruptErrorCode] $operationName interrupted", e)
    }
  }

  @SuppressLint("MissingPermission")
  fun connect(
    context: Context,
    device: BluetoothDevice,
    timeoutMs: Long,
    serviceUuid: String,
    writeCharacteristicUuid: String,
    notifyCharacteristicUuid: String,
    requestedMtu: Int,
    autoRetry: Boolean
  ): BluetoothDevice {
    val effectiveTimeout = if (timeoutMs > 0L) timeoutMs else DEFAULT_TIMEOUT_MS
    val parsedService = parseOptionalUuid(serviceUuid, "serviceUuid")
    val parsedWriteChar = parseOptionalUuid(writeCharacteristicUuid, "writeCharacteristicUuid")
    val parsedNotifyChar = parseOptionalUuid(notifyCharacteristicUuid, "notifyCharacteristicUuid")

    return submitIo("CONNECTION_FAILED", "BLE connect") {
      val maxAttempts = if (autoRetry) 2 else 1
      var lastError: Throwable? = null

      for (attempt in 1..maxAttempts) {
        if (isShutdown.get()) {
          throw IOException("[ESCPOS_ERR:DISCONNECTED] BLE manager is shut down")
        }
        closeInternal(notify = false)
        try {
          return@submitIo connectAttempt(
            context = context,
            device = device,
            timeoutMs = effectiveTimeout,
            serviceUuid = parsedService,
            writeCharUuid = parsedWriteChar,
            notifyCharUuid = parsedNotifyChar,
            requestedMtu = requestedMtu
          )
        } catch (e: GattStatusException) {
          closeInternal(notify = false)
          lastError = IOException(
            "[ESCPOS_ERR:CONNECTION_FAILED] BLE GATT connection failed for ${device.address} (status=${e.status})",
            e
          )
          // Retry once on Android's well-known transient GATT 133 error.
          if (e.status == GATT_ERROR_133 && attempt < maxAttempts && !isShutdown.get()) {
            try {
              Thread.sleep(250L)
            } catch (_: InterruptedException) {
              Thread.currentThread().interrupt()
              break
            }
            continue
          }
          throw lastError
        } catch (e: Throwable) {
          closeInternal(notify = false)
          throw e
        }
      }

      throw lastError ?: IOException(
        "[ESCPOS_ERR:CONNECTION_FAILED] Failed to connect BLE printer ${device.address}"
      )
    }
  }

  @SuppressLint("MissingPermission")
  @Suppress("DEPRECATION")
  private fun connectAttempt(
    context: Context,
    device: BluetoothDevice,
    timeoutMs: Long,
    serviceUuid: UUID?,
    writeCharUuid: UUID?,
    notifyCharUuid: UUID?,
    requestedMtu: Int
  ): BluetoothDevice {
    val connectFuture = CompletableFuture<Unit>()
    pendingConnect.set(connectFuture)

    val newGatt = device.connectGatt(context, false, gattCallback, BluetoothDevice.TRANSPORT_LE)
      ?: run {
        pendingConnect.compareAndSet(connectFuture, null)
        throw IOException("[ESCPOS_ERR:CONNECTION_FAILED] connectGatt returned null for ${device.address}")
      }
    gatt = newGatt
    connectedDevice = device
    negotiatedMtu = DEFAULT_MTU

    try {
      connectFuture.get(timeoutMs, TimeUnit.MILLISECONDS)
    } catch (_: TimeoutException) {
      pendingConnect.compareAndSet(connectFuture, null)
      throw IOException(
        "[ESCPOS_ERR:CONNECTION_TIMEOUT] Timed out connecting to BLE printer ${device.address} after ${timeoutMs}ms"
      )
    } catch (e: java.util.concurrent.ExecutionException) {
      throw e.cause ?: e
    }

    // Discover GATT services first (more reliable across Android BLE stacks than MTU-first).
    val servicesFuture = CompletableFuture<Unit>()
    pendingServices.set(servicesFuture)
    if (!newGatt.discoverServices()) {
      pendingServices.compareAndSet(servicesFuture, null)
      throw IOException("[ESCPOS_ERR:CONNECTION_FAILED] Failed to start BLE service discovery")
    }
    try {
      servicesFuture.get(timeoutMs, TimeUnit.MILLISECONDS)
    } catch (_: TimeoutException) {
      pendingServices.compareAndSet(servicesFuture, null)
      throw IOException(
        "[ESCPOS_ERR:CONNECTION_TIMEOUT] Timed out discovering BLE services for ${device.address}"
      )
    } catch (e: java.util.concurrent.ExecutionException) {
      throw e.cause ?: e
    }

    val resolvedWrite = resolveWriteCharacteristic(newGatt, serviceUuid, writeCharUuid)
      ?: throw IOException(
        "[ESCPOS_ERR:CONNECTION_FAILED] No writable BLE characteristic found on ${device.address}. " +
          "Provide explicit serviceUuid / writeCharacteristicUuid if your printer uses custom UUIDs."
      )
    writeCharacteristic = resolvedWrite

    // Negotiate ATT MTU after service discovery (best-effort; falls back safely to 23).
    if (requestedMtu > DEFAULT_MTU) {
      val clampedMtu = min(MAX_ATT_MTU, max(DEFAULT_MTU, requestedMtu))
      val mtuFuture = CompletableFuture<Int>()
      pendingMtu.set(mtuFuture)
      if (newGatt.requestMtu(clampedMtu)) {
        try {
          mtuFuture.get(min(timeoutMs, MTU_TIMEOUT_MS), TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
          pendingMtu.compareAndSet(mtuFuture, null)
          Thread.currentThread().interrupt()
        } catch (_: Throwable) {
          pendingMtu.compareAndSet(mtuFuture, null)
        }
      } else {
        pendingMtu.compareAndSet(mtuFuture, null)
      }
    }

    // Enable GATT notifications for two-way read() and await CCCD completion before returning
    // so the very first print chunk never collides with an in-flight descriptor write.
    val resolvedNotify = resolveNotifyCharacteristic(newGatt, resolvedWrite.service.uuid, notifyCharUuid)
    if (resolvedNotify != null) {
      enableNotificationsAndWait(newGatt, resolvedNotify, min(timeoutMs, DESCRIPTOR_TIMEOUT_MS))
    }

    if (isShutdown.get() || gatt !== newGatt) {
      throw IOException("[ESCPOS_ERR:DISCONNECTED] BLE connection closed during setup")
    }

    return device
  }

  private fun resolveWriteCharacteristic(
    g: BluetoothGatt,
    explicitService: UUID?,
    explicitChar: UUID?
  ): BluetoothGattCharacteristic? {
    val services = g.services ?: return null

    if (explicitService != null) {
      val svc = g.getService(explicitService) ?: return null
      if (explicitChar != null) {
        val ch = svc.getCharacteristic(explicitChar)
        return if (ch != null && isWritable(ch)) ch else null
      }
      return findPreferredWritable(svc.characteristics)
    }

    if (explicitChar != null) {
      for (svc in services) {
        val ch = svc.getCharacteristic(explicitChar)
        if (ch != null && isWritable(ch)) {
          return ch
        }
      }
      return null
    }

    // 1. Check well-known thermal printer service UUIDs first.
    for (knownSvcUuid in KNOWN_SERVICE_UUIDS) {
      val svc = g.getService(knownSvcUuid) ?: continue
      val match = findPreferredWritable(svc.characteristics)
      if (match != null) {
        return match
      }
    }

    // 2. Fallback: first writable characteristic outside standard system services.
    var fallbackWithResponse: BluetoothGattCharacteristic? = null
    for (svc in services) {
      if (svc.uuid in EXCLUDED_SYSTEM_SERVICES) {
        continue
      }
      for (ch in svc.characteristics) {
        if ((ch.properties and BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE) != 0) {
          return ch
        }
        if (fallbackWithResponse == null &&
          (ch.properties and BluetoothGattCharacteristic.PROPERTY_WRITE) != 0
        ) {
          fallbackWithResponse = ch
        }
      }
    }
    return fallbackWithResponse
  }

  private fun findPreferredWritable(
    characteristics: List<BluetoothGattCharacteristic>
  ): BluetoothGattCharacteristic? {
    for (knownCharUuid in KNOWN_WRITE_CHAR_UUIDS) {
      val ch = characteristics.firstOrNull { it.uuid == knownCharUuid && isWritable(it) }
      if (ch != null) return ch
    }
    return characteristics.firstOrNull {
      (it.properties and BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE) != 0
    } ?: characteristics.firstOrNull {
      (it.properties and BluetoothGattCharacteristic.PROPERTY_WRITE) != 0
    }
  }

  private fun isWritable(ch: BluetoothGattCharacteristic): Boolean {
    return (ch.properties and BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE) != 0 ||
      (ch.properties and BluetoothGattCharacteristic.PROPERTY_WRITE) != 0
  }

  private fun resolveNotifyCharacteristic(
    g: BluetoothGatt,
    activeServiceUuid: UUID,
    explicitNotify: UUID?
  ): BluetoothGattCharacteristic? {
    val services = g.services ?: return null
    if (explicitNotify != null) {
      for (svc in services) {
        val ch = svc.getCharacteristic(explicitNotify)
        if (ch != null && isNotifiable(ch)) return ch
      }
      return null
    }
    val activeSvc = g.getService(activeServiceUuid)
    return activeSvc?.characteristics?.firstOrNull { isNotifiable(it) }
  }

  private fun isNotifiable(ch: BluetoothGattCharacteristic): Boolean {
    return (ch.properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0 ||
      (ch.properties and BluetoothGattCharacteristic.PROPERTY_INDICATE) != 0
  }

  @SuppressLint("MissingPermission")
  @Suppress("DEPRECATION")
  private fun enableNotificationsAndWait(
    g: BluetoothGatt,
    ch: BluetoothGattCharacteristic,
    timeoutMs: Long
  ) {
    try {
      g.setCharacteristicNotification(ch, true)
      val cccd = ch.getDescriptor(CCCD_UUID) ?: return
      val value = if ((ch.properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0) {
        BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
      } else {
        BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
      }

      val descFuture = CompletableFuture<Int>()
      pendingDescriptorWrite.set(descFuture)
      val started = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        g.writeDescriptor(cccd, value) == android.bluetooth.BluetoothStatusCodes.SUCCESS
      } else {
        cccd.value = value
        g.writeDescriptor(cccd)
      }
      if (started) {
        try {
          descFuture.get(timeoutMs, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
          pendingDescriptorWrite.compareAndSet(descFuture, null)
          Thread.currentThread().interrupt()
        } catch (_: Throwable) {
          pendingDescriptorWrite.compareAndSet(descFuture, null)
        }
      } else {
        pendingDescriptorWrite.compareAndSet(descFuture, null)
      }
    } catch (_: Throwable) {
      // Optional two-way read; ignore if printer does not support CCCD.
    }
  }

  @SuppressLint("MissingPermission")
  @Suppress("DEPRECATION")
  fun write(data: ByteArray, chunkSize: Int, delayMs: Long): Int {
    return submitIo("WRITE_FAILED", "BLE write") {
      val activeGatt = gatt
      val activeChar = writeCharacteristic
      if (activeGatt == null || activeChar == null) {
        throw IOException("[ESCPOS_ERR:DISCONNECTED] BLE printer is not connected")
      }

      val maxMtuPayload = max(MIN_BLE_PAYLOAD, negotiatedMtu - ATT_HEADER_BYTES)
      val requestedChunk = if (chunkSize > 0) chunkSize else maxMtuPayload
      val effectiveChunk = min(requestedChunk, maxMtuPayload)
      val pause = if (delayMs > 0L) delayMs else 0L

      val writeType =
        if ((activeChar.properties and BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE) != 0) {
          BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
        } else {
          BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        }

      var offset = 0
      while (offset < data.size) {
        val len = min(effectiveChunk, data.size - offset)
        val chunk = data.copyOfRange(offset, offset + len)

        val writeFuture = CompletableFuture<Int>()
        pendingWrite.set(writeFuture)

        val started = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
          activeGatt.writeCharacteristic(activeChar, chunk, writeType) ==
            android.bluetooth.BluetoothStatusCodes.SUCCESS
        } else {
          activeChar.writeType = writeType
          activeChar.value = chunk
          activeGatt.writeCharacteristic(activeChar)
        }

        if (!started) {
          pendingWrite.compareAndSet(writeFuture, null)
          throw IOException("[ESCPOS_ERR:WRITE_FAILED] Failed to enqueue BLE write chunk")
        }

        val status = try {
          writeFuture.get(WRITE_CHUNK_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        } catch (_: TimeoutException) {
          pendingWrite.compareAndSet(writeFuture, null)
          // Fail-fast: close the stalled GATT connection so any late callback cannot
          // cross into a subsequent write operation.
          closeInternal(notify = true)
          throw IOException("[ESCPOS_ERR:WRITE_FAILED] Timed out waiting for BLE write callback")
        } catch (e: InterruptedException) {
          pendingWrite.compareAndSet(writeFuture, null)
          Thread.currentThread().interrupt()
          throw IOException("[ESCPOS_ERR:WRITE_FAILED] BLE write interrupted", e)
        } catch (e: java.util.concurrent.ExecutionException) {
          pendingWrite.compareAndSet(writeFuture, null)
          throw e.cause ?: IOException("[ESCPOS_ERR:WRITE_FAILED] BLE write interrupted", e)
        }

        if (status != BluetoothGatt.GATT_SUCCESS) {
          throw IOException("[ESCPOS_ERR:WRITE_FAILED] BLE write failed (GATT status=$status)")
        }

        offset += len
        if (pause > 0L && offset < data.size) {
          try {
            Thread.sleep(pause)
          } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
            throw IOException("[ESCPOS_ERR:WRITE_FAILED] BLE write interrupted", e)
          }
        }
      }

      data.size
    }
  }

  fun read(timeoutMs: Long): ByteArray {
    val waitMs = if (timeoutMs > 0L) timeoutMs else 1_000L
    return submitIo("DISCONNECTED", "BLE read") {
      if (isShutdown.get() || gatt == null || writeCharacteristic == null) {
        throw IOException("[ESCPOS_ERR:DISCONNECTED] BLE printer is not connected")
      }
      val first = try {
        readQueue.poll(waitMs, TimeUnit.MILLISECONDS)
      } catch (e: InterruptedException) {
        Thread.currentThread().interrupt()
        throw IOException("[ESCPOS_ERR:DISCONNECTED] BLE read interrupted", e)
      } ?: return@submitIo ByteArray(0)

      val chunks = mutableListOf(first)
      val coalesceDeadline =
        System.currentTimeMillis() + max(READ_COALESCE_MS, min(waitMs, MAX_READ_COALESCE_TOTAL_MS))

      // Coalesce multi-notification BLE responses arriving within 20ms, bounded by total deadline.
      while (true) {
        val remaining = coalesceDeadline - System.currentTimeMillis()
        if (remaining <= 0L) break
        val next = try {
          readQueue.poll(min(READ_COALESCE_MS, remaining), TimeUnit.MILLISECONDS)
        } catch (e: InterruptedException) {
          Thread.currentThread().interrupt()
          throw IOException("[ESCPOS_ERR:DISCONNECTED] BLE read interrupted", e)
        } ?: break
        chunks.add(next)
      }

      if (chunks.size == 1) return@submitIo first
      val total = chunks.sumOf { it.size }
      val out = ByteArray(total)
      var pos = 0
      for (c in chunks) {
        System.arraycopy(c, 0, out, pos, c.size)
        pos += c.size
      }
      out
    }
  }

  fun disconnect() {
    if (isShutdown.get()) {
      closeInternal(notify = false)
      return
    }
    val future = try {
      ioExecutor.submit {
        closeInternal(notify = true)
      }
    } catch (_: RejectedExecutionException) {
      closeInternal(notify = false)
      return
    }
    try {
      future.get()
    } catch (_: InterruptedException) {
      future.cancel(true)
      Thread.currentThread().interrupt()
    }
  }

  /** Non-blocking cleanup safe to call from `onHostDestroy()` on the UI thread. */
  fun shutdown() {
    isShutdown.set(true)
    failPendingOperations(IOException("[ESCPOS_ERR:DISCONNECTED] BLE manager shut down"))
    closeInternal(notify = false)
    ioExecutor.shutdownNow()
  }

  private fun failPendingOperations(error: Throwable) {
    pendingConnect.getAndSet(null)?.completeExceptionally(error)
    pendingServices.getAndSet(null)?.completeExceptionally(error)
    pendingMtu.getAndSet(null)?.completeExceptionally(error)
    pendingDescriptorWrite.getAndSet(null)?.completeExceptionally(error)
    pendingWrite.getAndSet(null)?.completeExceptionally(error)
  }

  @SuppressLint("MissingPermission")
  private fun closeInternal(notify: Boolean) {
    val prevAddress: String?
    val activeGatt: BluetoothGatt?
    synchronized(closeLock) {
      prevAddress = connectedDevice?.address
      activeGatt = gatt
      gatt = null
      connectedDevice = null
      writeCharacteristic = null
      negotiatedMtu = DEFAULT_MTU
      readQueue.clear()
    }

    if (activeGatt != null) {
      try {
        activeGatt.disconnect()
      } catch (_: Throwable) {
      }
      try {
        activeGatt.close()
      } catch (_: Throwable) {
      }
    }

    if (notify && prevAddress != null) {
      onDisconnected(prevAddress)
    }
  }

  private fun parseOptionalUuid(raw: String, fieldName: String): UUID? {
    val trimmed = raw.trim()
    if (trimmed.isEmpty()) return null
    return parseBleUuid(trimmed, fieldName)
  }

  private class GattStatusException(val status: Int) :
    IOException("GATT connection failed with status=$status")
}
