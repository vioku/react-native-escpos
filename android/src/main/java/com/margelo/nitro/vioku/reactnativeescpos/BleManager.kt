package com.margelo.nitro.vioku.reactnativeescpos

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager as AndroidBluetoothManager
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.ParcelUuid
import androidx.core.content.ContextCompat
import com.facebook.proguard.annotations.DoNotStrip
import com.facebook.react.bridge.LifecycleEventListener
import com.facebook.react.bridge.ReactApplicationContext
import com.margelo.nitro.NitroModules
import com.margelo.nitro.core.ArrayBuffer
import com.margelo.nitro.core.NullType
import com.margelo.nitro.core.Promise
import java.util.UUID
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

@DoNotStrip
class BleManager : HybridBleManagerSpec() {
  private val deviceFoundListeners = CopyOnWriteArrayList<(NativeBleDevice) -> Unit>()
  private val scanFinishedListeners = CopyOnWriteArrayList<() -> Unit>()
  private val scanFailedListeners = CopyOnWriteArrayList<(Double, String) -> Unit>()
  private val connectedListeners = CopyOnWriteArrayList<(NativeBleDevice) -> Unit>()
  private val disconnectedListeners = CopyOnWriteArrayList<(String) -> Unit>()
  private val connectionFailedListeners = CopyOnWriteArrayList<(String, String) -> Unit>()
  private val stateChangedListeners = CopyOnWriteArrayList<(Boolean) -> Unit>()

  private val receiverRegistered = AtomicBoolean(false)
  private val lifecycleRegistered = AtomicBoolean(false)
  private val scanning = AtomicBoolean(false)

  private val stateReceiver = object : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
      if (intent.action == BluetoothAdapter.ACTION_STATE_CHANGED) {
        val state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)
        if (state == BluetoothAdapter.STATE_ON) {
          stateChangedListeners.forEach { it(true) }
        } else if (state == BluetoothAdapter.STATE_OFF) {
          stopScanInternal(notifyListeners = true)
          stateChangedListeners.forEach { it(false) }
        }
      }
    }
  }

  private val scanTimer = Executors.newSingleThreadScheduledExecutor { runnable ->
    Thread(runnable, "escpos-ble-scan-timer").apply { isDaemon = true }
  }

  @Volatile
  private var scanTimeoutTask: ScheduledFuture<*>? = null

  private val connection = BleConnection { address ->
    disconnectedListeners.forEach { it(address) }
  }

  private val scanCallback = object : ScanCallback() {
    @SuppressLint("MissingPermission")
    override fun onScanResult(callbackType: Int, result: ScanResult) {
      emitScanResult(result)
    }

    @SuppressLint("MissingPermission")
    override fun onBatchScanResults(results: MutableList<ScanResult>) {
      for (res in results) {
        emitScanResult(res)
      }
    }

    override fun onScanFailed(errorCode: Int) {
      if (scanning.compareAndSet(true, false)) {
        cancelScanTimeout()
        val reason = describeScanError(errorCode)
        scanFailedListeners.forEach { it(errorCode.toDouble(), reason) }
        scanFinishedListeners.forEach { it() }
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

  private fun describeScanError(errorCode: Int): String {
    return when (errorCode) {
      ScanCallback.SCAN_FAILED_ALREADY_STARTED -> "BLE scan already started"
      ScanCallback.SCAN_FAILED_APPLICATION_REGISTRATION_FAILED -> "BLE app registration failed"
      ScanCallback.SCAN_FAILED_INTERNAL_ERROR -> "BLE scanner internal error"
      ScanCallback.SCAN_FAILED_FEATURE_UNSUPPORTED -> "BLE scanning feature unsupported"
      else -> "BLE scan failed (code=$errorCode)"
    }
  }

  private fun requireContext(): ReactApplicationContext {
    val ctx = NitroModules.applicationContext
      ?: throw IllegalStateException(
        "[ESCPOS_ERR:INTERNAL_ERROR] ReactApplicationContext is not initialized"
      )
    ensureRegistered(ctx)
    return ctx
  }

  private fun getAdapter(context: Context): BluetoothAdapter? {
    val manager = context.getSystemService(AndroidBluetoothManager::class.java)
    return manager?.adapter
  }

  private fun requireAdapter(context: Context): BluetoothAdapter {
    if (!context.packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE)) {
      throw IllegalStateException(
        "[ESCPOS_ERR:BLUETOOTH_UNSUPPORTED] Bluetooth Low Energy is not supported on this device"
      )
    }
    return getAdapter(context)
      ?: throw IllegalStateException(
        "[ESCPOS_ERR:BLUETOOTH_UNSUPPORTED] Bluetooth is not supported on this device"
      )
  }

  private fun ensureRegistered(context: ReactApplicationContext) {
    if (receiverRegistered.compareAndSet(false, true)) {
      val filter = IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED)
      ContextCompat.registerReceiver(
        context,
        stateReceiver,
        filter,
        ContextCompat.RECEIVER_EXPORTED
      )
    }
    if (lifecycleRegistered.compareAndSet(false, true)) {
      context.addLifecycleEventListener(lifecycleListener)
    }
  }

  @SuppressLint("MissingPermission")
  private fun emitScanResult(result: ScanResult) {
    val ctx = NitroModules.applicationContext ?: return
    val device = result.device ?: return
    val recordName = result.scanRecord?.deviceName
    val deviceName = if (BluetoothPermissions.hasConnectPermission(ctx)) {
      try {
        device.name
      } catch (_: SecurityException) {
        null
      }
    } else {
      null
    }
    val model = NativeBleDevice(
      name = deviceName ?: recordName ?: "",
      address = device.address,
      rssi = result.rssi.toDouble(),
      connected = connection.isConnectedTo(device.address)
    )
    deviceFoundListeners.forEach { it(model) }
  }

  private fun cancelScanTimeout() {
    scanTimeoutTask?.cancel(false)
    scanTimeoutTask = null
  }

  @SuppressLint("MissingPermission")
  private fun stopScanInternal(notifyListeners: Boolean) {
    cancelScanTimeout()
    val wasScanning = scanning.getAndSet(false)
    val ctx = NitroModules.applicationContext
    if (ctx != null && BluetoothPermissions.hasScanPermission(ctx)) {
      try {
        getAdapter(ctx)?.bluetoothLeScanner?.stopScan(scanCallback)
      } catch (_: Throwable) {
      }
    }
    if (notifyListeners && wasScanning) {
      scanFinishedListeners.forEach { it() }
    }
  }

  private fun cleanup() {
    stopScanInternal(notifyListeners = false)
    val ctx = NitroModules.applicationContext
    if (ctx != null && receiverRegistered.compareAndSet(true, false)) {
      try {
        ctx.unregisterReceiver(stateReceiver)
      } catch (_: IllegalArgumentException) {
      }
    }
    if (ctx != null && lifecycleRegistered.compareAndSet(true, false)) {
      try {
        ctx.removeLifecycleEventListener(lifecycleListener)
      } catch (_: Throwable) {
      }
    }
    scanTimer.shutdownNow()
    connection.shutdown()
    deviceFoundListeners.clear()
    scanFinishedListeners.clear()
    scanFailedListeners.clear()
    connectedListeners.clear()
    disconnectedListeners.clear()
    connectionFailedListeners.clear()
    stateChangedListeners.clear()
  }

  @SuppressLint("MissingPermission")
  private fun toNativeDevice(context: Context, device: BluetoothDevice, rssi: Int = 0): NativeBleDevice {
    val name = if (BluetoothPermissions.hasConnectPermission(context)) {
      try {
        device.name ?: ""
      } catch (_: SecurityException) {
        ""
      }
    } else {
      ""
    }
    return NativeBleDevice(
      name = name,
      address = device.address,
      rssi = rssi.toDouble(),
      connected = connection.isConnectedTo(device.address)
    )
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
    return ctx.packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE) &&
      getAdapter(ctx) != null
  }

  override fun isEnabled(): Promise<Boolean> {
    return Promise.async {
      val ctx = requireContext()
      getAdapter(ctx)?.isEnabled == true
    }
  }

  override fun hasPermissions(): Boolean {
    val ctx = NitroModules.applicationContext ?: return false
    return BluetoothPermissions.hasAllPermissions(ctx)
  }

  override fun requestPermissions(): Promise<Boolean> {
    val promise = Promise<Boolean>()
    try {
      val ctx = requireContext()
      BluetoothPermissions.requestAllPermissions(ctx, promise)
    } catch (e: Throwable) {
      promise.reject(e)
    }
    return promise
  }

  @SuppressLint("MissingPermission")
  override fun startScan(options: NativeBleScanOptions): Promise<Unit> {
    return Promise.async {
      val ctx = requireContext()
      val adapter = requireAdapter(ctx)
      if (!adapter.isEnabled) {
        throw IllegalStateException("[ESCPOS_ERR:BLUETOOTH_DISABLED] Bluetooth is disabled")
      }
      if (!BluetoothPermissions.hasScanPermission(ctx)) {
        throw SecurityException(
          "[ESCPOS_ERR:PERMISSION_DENIED] Missing Bluetooth scan permission"
        )
      }

      val scanner = adapter.bluetoothLeScanner
        ?: throw IllegalStateException(
          "[ESCPOS_ERR:BLUETOOTH_UNSUPPORTED] Bluetooth LE scanner is unavailable"
        )

      stopScanInternal(notifyListeners = false)

      val filters = options.serviceUuids.mapNotNull { raw ->
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) {
          null
        } else {
          val uuid = try {
            UUID.fromString(trimmed)
          } catch (_: IllegalArgumentException) {
            throw IllegalArgumentException(
              "[ESCPOS_ERR:INVALID_ARGUMENT] Invalid BLE service UUID filter: $raw"
            )
          }
          ScanFilter.Builder().setServiceUuid(ParcelUuid(uuid)).build()
        }
      }

      val settings = ScanSettings.Builder()
        .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
        .build()

      scanning.set(true)
      try {
        scanner.startScan(filters, settings, scanCallback)
      } catch (e: Throwable) {
        scanning.set(false)
        cancelScanTimeout()
        throw e
      }

      val timeoutMs = options.timeoutMs.toLong()
      if (timeoutMs > 0L) {
        scanTimeoutTask = scanTimer.schedule({
          stopScanInternal(notifyListeners = true)
        }, timeoutMs, TimeUnit.MILLISECONDS)
      }
    }
  }

  override fun stopScan(): Promise<Unit> {
    return Promise.async {
      stopScanInternal(notifyListeners = true)
    }
  }

  @SuppressLint("MissingPermission")
  override fun connect(
    address: String,
    options: NativeBleConnectOptions
  ): Promise<NativeBleDevice> {
    return Promise.async {
      val ctx = requireContext()
      val adapter = requireAdapter(ctx)
      if (!adapter.isEnabled) {
        throw IllegalStateException("[ESCPOS_ERR:BLUETOOTH_DISABLED] Bluetooth is disabled")
      }
      if (!BluetoothPermissions.hasConnectPermission(ctx)) {
        throw SecurityException(
          "[ESCPOS_ERR:PERMISSION_DENIED] Missing Bluetooth connect permission"
        )
      }
      if (!BluetoothAdapter.checkBluetoothAddress(address)) {
        throw IllegalArgumentException(
          "[ESCPOS_ERR:INVALID_ARGUMENT] Invalid Bluetooth MAC address: $address"
        )
      }

      // Stop active BLE scan before connecting to reduce radio contention.
      stopScanInternal(notifyListeners = true)

      val device = adapter.getRemoteDevice(address)
      try {
        connection.connect(
          context = ctx,
          device = device,
          timeoutMs = options.timeoutMs.toLong(),
          serviceUuid = options.serviceUuid,
          writeCharacteristicUuid = options.writeCharacteristicUuid,
          notifyCharacteristicUuid = options.notifyCharacteristicUuid,
          requestedMtu = options.mtu.toInt(),
          autoRetry = options.autoRetry
        )
        val model = toNativeDevice(ctx, device)
        connectedListeners.forEach { it(model) }
        model
      } catch (e: Throwable) {
        val cause = unwrapExecutionError(e)
        connectionFailedListeners.forEach { it(address, cause.message ?: "BLE connection failed") }
        throw cause
      }
    }
  }

  override fun disconnect(): Promise<Unit> {
    return Promise.async {
      try {
        connection.disconnect()
      } catch (e: Throwable) {
        throw unwrapExecutionError(e)
      }
    }
  }

  override fun getConnectedDevice(): Promise<Variant_NullType_NativeBleDevice> {
    return Promise.async {
      val ctx = requireContext()
      val dev = connection.currentDevice()
      if (dev == null) {
        Variant_NullType_NativeBleDevice.create(NullType.NULL)
      } else {
        Variant_NullType_NativeBleDevice.create(toNativeDevice(ctx, dev))
      }
    }
  }

  override fun getNegotiatedMtu(): Double {
    return connection.currentMtu().toDouble()
  }

  override fun write(data: ArrayBuffer, options: NativeWriteOptions): Promise<Double> {
    // Copy JS-backed ArrayBuffer synchronously on JS thread before dispatching to IO executor.
    val bytes = data.toByteArray()
    val chunkSize = options.chunkSize.toInt()
    val delayMs = options.delayMs.toLong()
    return Promise.async {
      try {
        connection.write(bytes, chunkSize, delayMs).toDouble()
      } catch (e: Throwable) {
        throw unwrapExecutionError(e)
      }
    }
  }

  override fun read(timeoutMs: Double): Promise<ArrayBuffer> {
    val timeout = timeoutMs.toLong()
    return Promise.async {
      try {
        val bytes = connection.read(timeout)
        ArrayBuffer.copy(bytes)
      } catch (e: Throwable) {
        throw unwrapExecutionError(e)
      }
    }
  }

  override fun onDeviceFound(callback: (device: NativeBleDevice) -> Unit): () -> Unit {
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

  override fun onConnected(callback: (device: NativeBleDevice) -> Unit): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    connectedListeners.add(callback)
    return { connectedListeners.remove(callback) }
  }

  override fun onDisconnected(callback: (address: String) -> Unit): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    disconnectedListeners.add(callback)
    return { disconnectedListeners.remove(callback) }
  }

  override fun onConnectionFailed(
    callback: (address: String, reason: String) -> Unit
  ): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    connectionFailedListeners.add(callback)
    return { connectionFailedListeners.remove(callback) }
  }

  override fun onBluetoothStateChanged(callback: (enabled: Boolean) -> Unit): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    stateChangedListeners.add(callback)
    return { stateChangedListeners.remove(callback) }
  }
}
