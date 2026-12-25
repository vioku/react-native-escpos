package com.margelo.nitro.vioku.reactnativeescpos

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager as AndroidUsbManager
import android.os.Build
import androidx.core.content.ContextCompat
import androidx.core.content.IntentCompat
import com.facebook.proguard.annotations.DoNotStrip
import com.facebook.react.bridge.LifecycleEventListener
import com.facebook.react.bridge.ReactApplicationContext
import com.margelo.nitro.NitroModules
import com.margelo.nitro.core.ArrayBuffer
import com.margelo.nitro.core.Promise
import java.io.IOException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.ExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

@DoNotStrip
class UsbManager : HybridUsbManagerSpec() {
  companion object {
    private const val ACTION_USB_PERMISSION =
      "com.margelo.nitro.vioku.reactnativeescpos.USB_PERMISSION"
    private const val DEFAULT_PERMISSION_TIMEOUT_MS = 30_000L
  }

  private enum class PermissionOutcome {
    GRANTED,
    DENIED,
    TIMED_OUT,
    INTERRUPTED,
  }

  private val connections = ConcurrentHashMap<String, UsbConnection>()
  /** Fixed-size striped locks (bounded memory, safe against concurrent connect() per device). */
  private val connectLocks = Array(16) { Any() }
  private val pendingPermissions = ConcurrentHashMap<String, CompletableFuture<Boolean>>()
  private val permissionRequestCode = AtomicInteger(43000)

  private val deviceAttachedListeners = CopyOnWriteArrayList<(NativeUsbDevice) -> Unit>()
  private val deviceDetachedListeners = CopyOnWriteArrayList<(String, Double, Double) -> Unit>()
  private val connectedListeners = CopyOnWriteArrayList<(NativeUsbDevice) -> Unit>()
  private val disconnectedListeners = CopyOnWriteArrayList<(String) -> Unit>()
  private val connectionFailedListeners = CopyOnWriteArrayList<(String, String) -> Unit>()

  private val receiversRegistered = AtomicBoolean(false)
  private val lifecycleRegistered = AtomicBoolean(false)
  private val isShutdown = AtomicBoolean(false)

  private val permissionReceiver = object : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
      if (intent.action != ACTION_USB_PERMISSION) return
      val device = IntentCompat.getParcelableExtra(
        intent,
        AndroidUsbManager.EXTRA_DEVICE,
        UsbDevice::class.java
      ) ?: return
      val granted = intent.getBooleanExtra(AndroidUsbManager.EXTRA_PERMISSION_GRANTED, false)
      pendingPermissions.remove(device.deviceName)?.complete(granted)
    }
  }

  private val usbSystemReceiver = object : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
      val device = IntentCompat.getParcelableExtra(
        intent,
        AndroidUsbManager.EXTRA_DEVICE,
        UsbDevice::class.java
      ) ?: return

      when (intent.action) {
        AndroidUsbManager.ACTION_USB_DEVICE_ATTACHED -> {
          val manager = getAndroidUsbManager(context) ?: return
          val model = toNativeDevice(manager, device)
          deviceAttachedListeners.forEach { it(model) }
        }

        AndroidUsbManager.ACTION_USB_DEVICE_DETACHED -> {
          val id = device.deviceName
          pendingPermissions.remove(id)?.complete(false)
          connections.remove(id)?.disconnect()
          deviceDetachedListeners.forEach {
            it(id, device.vendorId.toDouble(), device.productId.toDouble())
          }
        }
      }
    }
  }

  private val lifecycleListener = object : LifecycleEventListener {
    override fun onHostResume() {}
    override fun onHostPause() {}
    override fun onHostDestroy() {
      cleanup()
    }
  }

  private fun requireContext(): ReactApplicationContext {
    if (isShutdown.get()) {
      throw IllegalStateException("[ESCPOS_ERR:DISCONNECTED] UsbManager is shut down")
    }
    val ctx = NitroModules.applicationContext
      ?: throw IllegalStateException(
        "[ESCPOS_ERR:INTERNAL_ERROR] ReactApplicationContext is not initialized"
      )
    ensureRegistered(ctx)
    return ctx
  }

  private fun getAndroidUsbManager(context: Context): AndroidUsbManager? {
    if (!context.packageManager.hasSystemFeature(PackageManager.FEATURE_USB_HOST)) {
      return null
    }
    return context.getSystemService(Context.USB_SERVICE) as? AndroidUsbManager
  }

  private fun requireAndroidUsbManager(context: Context): AndroidUsbManager {
    return getAndroidUsbManager(context)
      ?: throw IllegalStateException(
        "[ESCPOS_ERR:UNSUPPORTED_PLATFORM] USB Host (OTG) is not supported on this Android device"
      )
  }

  private fun ensureRegistered(context: ReactApplicationContext) {
    if (receiversRegistered.compareAndSet(false, true)) {
      ContextCompat.registerReceiver(
        context,
        permissionReceiver,
        IntentFilter(ACTION_USB_PERMISSION),
        ContextCompat.RECEIVER_NOT_EXPORTED
      )
      val systemFilter = IntentFilter().apply {
        addAction(AndroidUsbManager.ACTION_USB_DEVICE_ATTACHED)
        addAction(AndroidUsbManager.ACTION_USB_DEVICE_DETACHED)
      }
      ContextCompat.registerReceiver(
        context,
        usbSystemReceiver,
        systemFilter,
        ContextCompat.RECEIVER_EXPORTED
      )
    }
    if (lifecycleRegistered.compareAndSet(false, true)) {
      context.addLifecycleEventListener(lifecycleListener)
    }
  }

  private fun cleanup() {
    isShutdown.set(true)
    val ctx = NitroModules.applicationContext
    if (ctx != null && receiversRegistered.compareAndSet(true, false)) {
      try {
        ctx.unregisterReceiver(permissionReceiver)
      } catch (_: IllegalArgumentException) {
      }
      try {
        ctx.unregisterReceiver(usbSystemReceiver)
      } catch (_: IllegalArgumentException) {
      }
    }
    if (ctx != null && lifecycleRegistered.compareAndSet(true, false)) {
      try {
        ctx.removeLifecycleEventListener(lifecycleListener)
      } catch (_: Throwable) {
      }
    }

    for ((_, future) in pendingPermissions) {
      future.complete(false)
    }
    pendingPermissions.clear()

    val snapshot = connections.values.toList()
    connections.clear()
    for (conn in snapshot) {
      conn.shutdown()
    }
  }

  private fun findDevice(manager: AndroidUsbManager, deviceId: String): UsbDevice? {
    val trimmed = deviceId.trim()
    if (trimmed.isEmpty()) return null
    return manager.deviceList[trimmed]
  }

  private fun toNativeDevice(manager: AndroidUsbManager, device: UsbDevice): NativeUsbDevice {
    val granted = manager.hasPermission(device)
    // Android 10+ (API 29+) throws SecurityException if serialNumber is accessed without permission.
    val serial = if (granted) {
      try {
        device.serialNumber ?: ""
      } catch (_: SecurityException) {
        ""
      }
    } else {
      ""
    }
    return NativeUsbDevice(
      id = device.deviceName,
      deviceId = device.deviceId.toDouble(),
      vendorId = device.vendorId.toDouble(),
      productId = device.productId.toDouble(),
      productName = device.productName ?: "",
      manufacturerName = device.manufacturerName ?: "",
      serialNumber = serial,
      isPrinterClass = UsbConnection.isPrinterClass(device),
      hasPermission = granted,
      connected = connections[device.deviceName]?.isConnected() == true
    )
  }

  private fun requestPermissionSync(
    context: ReactApplicationContext,
    manager: AndroidUsbManager,
    device: UsbDevice,
    timeoutMs: Long
  ): PermissionOutcome {
    if (manager.hasPermission(device)) {
      return PermissionOutcome.GRANTED
    }
    val key = device.deviceName
    val newFuture = CompletableFuture<Boolean>()
    val existing = pendingPermissions.putIfAbsent(key, newFuture)
    val future = existing ?: newFuture
    val isInitiator = existing == null

    var createdPendingIntent: PendingIntent? = null
    if (isInitiator) {
      // Explicit intent + FLAG_MUTABLE (API 31+) is required on Android 14+ (API 34+) so
      // UsbManager can populate EXTRA_PERMISSION_GRANTED without throwing IllegalArgumentException.
      val intent = Intent(ACTION_USB_PERMISSION).setPackage(context.packageName)
      val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
      } else {
        PendingIntent.FLAG_UPDATE_CURRENT
      }
      val pendingIntent = PendingIntent.getBroadcast(
        context,
        permissionRequestCode.incrementAndGet(),
        intent,
        flags
      )
      createdPendingIntent = pendingIntent

      try {
        manager.requestPermission(device, pendingIntent)
      } catch (e: Throwable) {
        pendingPermissions.remove(key, future)
        future.complete(false)
        try {
          pendingIntent.cancel()
        } catch (_: Throwable) {
        }
        throw RuntimeException(
          "[ESCPOS_ERR:PERMISSION_DENIED] Failed to request USB permission: ${e.message}",
          e
        )
      }
    }

    val waitMs = if (timeoutMs > 0L) timeoutMs else DEFAULT_PERMISSION_TIMEOUT_MS
    return try {
      val granted = future.get(waitMs, TimeUnit.MILLISECONDS)
      if (granted) PermissionOutcome.GRANTED else PermissionOutcome.DENIED
    } catch (_: TimeoutException) {
      PermissionOutcome.TIMED_OUT
    } catch (_: InterruptedException) {
      Thread.currentThread().interrupt()
      PermissionOutcome.INTERRUPTED
    } finally {
      if (isInitiator) {
        pendingPermissions.remove(key, future)
        if (!future.isDone) {
          future.complete(false)
        }
        try {
          createdPendingIntent?.cancel()
        } catch (_: Throwable) {
        }
      }
    }
  }

  private fun unwrapExecutionError(err: Throwable): Throwable {
    var current: Throwable = err
    while (current is ExecutionException && current.cause != null) {
      current = current.cause!!
    }
    return current
  }

  override fun isSupported(): Boolean {
    val ctx = NitroModules.applicationContext ?: return false
    return getAndroidUsbManager(ctx) != null
  }

  override fun getDevices(onlyPrinters: Boolean): Promise<Array<NativeUsbDevice>> {
    return Promise.async {
      val ctx = requireContext()
      val manager = requireAndroidUsbManager(ctx)
      manager.deviceList.values
        .filter { !onlyPrinters || UsbConnection.isLikelyPrinter(it) }
        .map { toNativeDevice(manager, it) }
        .toTypedArray()
    }
  }

  override fun hasPermission(deviceId: String): Boolean {
    val ctx = NitroModules.applicationContext ?: return false
    val manager = getAndroidUsbManager(ctx) ?: return false
    val device = findDevice(manager, deviceId) ?: return false
    return manager.hasPermission(device)
  }

  override fun requestPermission(deviceId: String, timeoutMs: Double): Promise<Boolean> {
    return Promise.async {
      val ctx = requireContext()
      val manager = requireAndroidUsbManager(ctx)
      val device = findDevice(manager, deviceId)
        ?: throw IllegalArgumentException(
          "[ESCPOS_ERR:DEVICE_NOT_FOUND] USB device not found: $deviceId"
        )
      requestPermissionSync(ctx, manager, device, timeoutMs.toLong()) == PermissionOutcome.GRANTED
    }
  }

  override fun connect(
    deviceId: String,
    options: NativeUsbConnectOptions
  ): Promise<NativeUsbDevice> {
    return Promise.async {
      val ctx = requireContext()
      val manager = requireAndroidUsbManager(ctx)
      val initialDevice = findDevice(manager, deviceId)
        ?: throw IllegalArgumentException(
          "[ESCPOS_ERR:DEVICE_NOT_FOUND] USB device not found: $deviceId"
        )

      val id = initialDevice.deviceName

      // Request USB permission OUTSIDE the striped connect lock so the 30s system dialog
      // never blocks other USB devices or disconnect operations.
      if (!manager.hasPermission(initialDevice)) {
        if (!options.autoRequestPermission) {
          throw SecurityException(
            "[ESCPOS_ERR:PERMISSION_DENIED] USB permission not granted for $id"
          )
        }
        when (requestPermissionSync(ctx, manager, initialDevice, options.permissionTimeoutMs.toLong())) {
          PermissionOutcome.GRANTED -> Unit
          PermissionOutcome.TIMED_OUT -> throw SecurityException(
            "[ESCPOS_ERR:PERMISSION_DENIED] Timed out waiting for USB permission for $id"
          )
          PermissionOutcome.INTERRUPTED -> throw SecurityException(
            "[ESCPOS_ERR:PERMISSION_DENIED] USB permission request interrupted for $id"
          )
          PermissionOutcome.DENIED -> throw SecurityException(
            "[ESCPOS_ERR:PERMISSION_DENIED] User denied USB permission for $id"
          )
        }
      }

      val lock = connectLocks[(id.hashCode() and 0x7fffffff) % connectLocks.size]

      synchronized(lock) {
        if (isShutdown.get()) {
          throw IllegalStateException("[ESCPOS_ERR:DISCONNECTED] UsbManager is shut down")
        }

        // Re-verify device is still physically attached after permission dialog.
        val device = manager.deviceList[id]
          ?: throw IllegalArgumentException(
            "[ESCPOS_ERR:DEVICE_NOT_FOUND] USB device $id was detached before connect completed"
          )

        // Replace any existing connection for this USB device and emit `disconnected` for it.
        connections.remove(id)?.disconnect()

        val conn = UsbConnection(id, device) { closedConn ->
          connections.remove(closedConn.id, closedConn)
          disconnectedListeners.forEach { it(closedConn.id) }
        }

        try {
          conn.open(
            androidUsbManager = manager,
            interfaceIndex = options.interfaceIndex.toInt(),
            forceClaim = options.forceClaim,
            timeoutMs = options.timeoutMs.toInt()
          )
          if (isShutdown.get()) {
            conn.shutdown()
            throw IllegalStateException("[ESCPOS_ERR:DISCONNECTED] UsbManager is shut down")
          }
          connections[id] = conn
          val model = toNativeDevice(manager, device)
          connectedListeners.forEach { it(model) }
          model
        } catch (e: Throwable) {
          conn.shutdown()
          val cause = unwrapExecutionError(e)
          connectionFailedListeners.forEach { it(id, cause.message ?: "USB connection failed") }
          throw cause
        }
      }
    }
  }

  override fun disconnect(deviceId: String): Promise<Unit> {
    return Promise.async {
      val trimmed = deviceId.trim()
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

  override fun getConnectedDevices(): Promise<Array<NativeUsbDevice>> {
    return Promise.async {
      val ctx = requireContext()
      val manager = requireAndroidUsbManager(ctx)
      val attached = manager.deviceList
      connections.values
        .filter { it.isConnected() && attached.containsKey(it.id) }
        .map { toNativeDevice(manager, it.device) }
        .toTypedArray()
    }
  }

  override fun write(
    deviceId: String,
    data: ArrayBuffer,
    options: NativeWriteOptions
  ): Promise<Double> {
    // Copy JS-backed ArrayBuffer synchronously on JS thread before dispatching to IO executor.
    val bytes = data.toByteArray()
    val chunkSize = options.chunkSize.toInt()
    val delayMs = options.delayMs.toLong()
    val id = deviceId.trim()
    return Promise.async {
      val conn = connections[id]
        ?: throw IOException("[ESCPOS_ERR:DISCONNECTED] USB printer $id is not connected")
      try {
        conn.write(bytes, chunkSize, delayMs).toDouble()
      } catch (e: Throwable) {
        throw unwrapExecutionError(e)
      }
    }
  }

  override fun read(deviceId: String, timeoutMs: Double): Promise<ArrayBuffer> {
    val timeout = timeoutMs.toInt()
    val id = deviceId.trim()
    return Promise.async {
      val conn = connections[id]
        ?: throw IOException("[ESCPOS_ERR:DISCONNECTED] USB printer $id is not connected")
      try {
        val bytes = conn.read(timeout)
        ArrayBuffer.copy(bytes)
      } catch (e: Throwable) {
        throw unwrapExecutionError(e)
      }
    }
  }

  override fun onDeviceAttached(callback: (device: NativeUsbDevice) -> Unit): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    deviceAttachedListeners.add(callback)
    return { deviceAttachedListeners.remove(callback) }
  }

  override fun onDeviceDetached(
    callback: (id: String, vendorId: Double, productId: Double) -> Unit
  ): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    deviceDetachedListeners.add(callback)
    return { deviceDetachedListeners.remove(callback) }
  }

  override fun onConnected(callback: (device: NativeUsbDevice) -> Unit): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    connectedListeners.add(callback)
    return { connectedListeners.remove(callback) }
  }

  override fun onDisconnected(callback: (id: String) -> Unit): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    disconnectedListeners.add(callback)
    return { disconnectedListeners.remove(callback) }
  }

  override fun onConnectionFailed(
    callback: (id: String, reason: String) -> Unit
  ): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    connectionFailedListeners.add(callback)
    return { connectionFailedListeners.remove(callback) }
  }
}
