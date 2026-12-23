package com.margelo.nitro.vioku.reactnativeescpos

import android.annotation.SuppressLint
import android.app.Activity
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager as AndroidBluetoothManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import androidx.core.content.ContextCompat
import androidx.core.content.IntentCompat
import com.facebook.proguard.annotations.DoNotStrip
import com.facebook.react.bridge.BaseActivityEventListener
import com.facebook.react.bridge.LifecycleEventListener
import com.facebook.react.bridge.ReactApplicationContext
import com.margelo.nitro.NitroModules
import com.margelo.nitro.core.ArrayBuffer
import com.margelo.nitro.core.NullType
import com.margelo.nitro.core.Promise
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.ExecutionException
import java.util.concurrent.atomic.AtomicBoolean

@DoNotStrip
class BluetoothManager : HybridBluetoothManagerSpec() {
  companion object {
    private const val REQUEST_ENABLE_BT = 42100
  }

  private val deviceFoundListeners = CopyOnWriteArrayList<(NativePrinterDevice) -> Unit>()
  private val discoveryFinishedListeners = CopyOnWriteArrayList<() -> Unit>()
  private val connectedListeners = CopyOnWriteArrayList<(NativePrinterDevice) -> Unit>()
  private val disconnectedListeners = CopyOnWriteArrayList<(String) -> Unit>()
  private val connectionFailedListeners = CopyOnWriteArrayList<(String, String) -> Unit>()
  private val stateChangedListeners = CopyOnWriteArrayList<(Boolean) -> Unit>()

  private val receiverRegistered = AtomicBoolean(false)
  private val lifecycleRegistered = AtomicBoolean(false)

  private val connection = BluetoothConnection { address ->
    disconnectedListeners.forEach { it(address) }
  }

  private val broadcastReceiver = object : BroadcastReceiver() {
    @SuppressLint("MissingPermission")
    override fun onReceive(context: Context, intent: Intent) {
      when (intent.action) {
        BluetoothDevice.ACTION_FOUND -> {
          val device = IntentCompat.getParcelableExtra(
            intent,
            BluetoothDevice.EXTRA_DEVICE,
            BluetoothDevice::class.java
          ) ?: return
          val model = toNativeDevice(context, device)
          deviceFoundListeners.forEach { it(model) }
        }

        BluetoothAdapter.ACTION_DISCOVERY_FINISHED -> {
          discoveryFinishedListeners.forEach { it() }
        }

        BluetoothAdapter.ACTION_STATE_CHANGED -> {
          val state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)
          if (state == BluetoothAdapter.STATE_ON) {
            stateChangedListeners.forEach { it(true) }
          } else if (state == BluetoothAdapter.STATE_OFF) {
            stateChangedListeners.forEach { it(false) }
          }
        }

        BluetoothDevice.ACTION_ACL_DISCONNECTED -> {
          val device = IntentCompat.getParcelableExtra(
            intent,
            BluetoothDevice.EXTRA_DEVICE,
            BluetoothDevice::class.java
          ) ?: return
          connection.handleAclDisconnected(device.address)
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
    return getAdapter(context)
      ?: throw IllegalStateException(
        "[ESCPOS_ERR:BLUETOOTH_UNSUPPORTED] Bluetooth is not supported on this device"
      )
  }

  private fun ensureRegistered(context: ReactApplicationContext) {
    if (receiverRegistered.compareAndSet(false, true)) {
      val filter = IntentFilter().apply {
        addAction(BluetoothDevice.ACTION_FOUND)
        addAction(BluetoothAdapter.ACTION_DISCOVERY_FINISHED)
        addAction(BluetoothAdapter.ACTION_STATE_CHANGED)
        addAction(BluetoothDevice.ACTION_ACL_DISCONNECTED)
      }
      ContextCompat.registerReceiver(
        context,
        broadcastReceiver,
        filter,
        ContextCompat.RECEIVER_EXPORTED
      )
    }
    if (lifecycleRegistered.compareAndSet(false, true)) {
      context.addLifecycleEventListener(lifecycleListener)
    }
  }

  private fun cleanup() {
    val ctx = NitroModules.applicationContext
    if (ctx != null && receiverRegistered.compareAndSet(true, false)) {
      try {
        ctx.unregisterReceiver(broadcastReceiver)
      } catch (_: IllegalArgumentException) {
      }
    }
    if (ctx != null && lifecycleRegistered.compareAndSet(true, false)) {
      ctx.removeLifecycleEventListener(lifecycleListener)
    }
    connection.shutdown()
  }

  @SuppressLint("MissingPermission")
  private fun toNativeDevice(context: Context, device: BluetoothDevice): NativePrinterDevice {
    val canReadMeta = BluetoothPermissions.hasConnectPermission(context)
    val name = if (canReadMeta) device.name ?: "" else ""
    val bonded = if (canReadMeta) device.bondState == BluetoothDevice.BOND_BONDED else false
    return NativePrinterDevice(
      name = name,
      address = device.address,
      bonded = bonded,
      connected = connection.isConnectedTo(device.address)
    )
  }

  private fun unwrapExecutionError(err: Throwable): Throwable {
    return if (err is ExecutionException && err.cause != null) err.cause!! else err
  }

  override fun isSupported(): Boolean {
    val ctx = NitroModules.applicationContext ?: return false
    return getAdapter(ctx) != null
  }

  override fun isEnabled(): Promise<Boolean> {
    return Promise.async {
      val ctx = requireContext()
      val adapter = getAdapter(ctx) ?: return@async false
      adapter.isEnabled
    }
  }

  override fun requestEnable(): Promise<Boolean> {
    val promise = Promise<Boolean>()
    try {
      val ctx = requireContext()
      val adapter = requireAdapter(ctx)
      if (adapter.isEnabled) {
        promise.resolve(true)
        return promise
      }
      if (!BluetoothPermissions.hasConnectPermission(ctx)) {
        promise.reject(
          SecurityException(
            "[ESCPOS_ERR:PERMISSION_DENIED] BLUETOOTH_CONNECT permission is required to enable Bluetooth"
          )
        )
        return promise
      }

      val activity = ctx.currentActivity
      if (activity == null) {
        promise.reject(
          IllegalStateException(
            "[ESCPOS_ERR:BLUETOOTH_DISABLED] No active Activity to prompt Bluetooth enable"
          )
        )
        return promise
      }

      val listener = object : BaseActivityEventListener() {
        override fun onActivityResult(
          act: Activity,
          requestCode: Int,
          resultCode: Int,
          data: Intent?
        ) {
          if (requestCode != REQUEST_ENABLE_BT) return
          ctx.removeActivityEventListener(this)
          promise.resolve(resultCode == Activity.RESULT_OK && adapter.isEnabled)
        }
      }

      ctx.addActivityEventListener(listener)
      try {
        val intent = Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE)
        @SuppressLint("MissingPermission")
        activity.startActivityForResult(intent, REQUEST_ENABLE_BT)
      } catch (e: Throwable) {
        ctx.removeActivityEventListener(listener)
        throw e
      }
    } catch (e: Throwable) {
      promise.reject(e)
    }
    return promise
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
  override fun getPairedDevices(): Promise<Array<NativePrinterDevice>> {
    return Promise.async {
      val ctx = requireContext()
      val adapter = requireAdapter(ctx)
      if (!BluetoothPermissions.hasConnectPermission(ctx)) {
        throw SecurityException(
          "[ESCPOS_ERR:PERMISSION_DENIED] Missing Bluetooth connect permission"
        )
      }
      val bonded = adapter.bondedDevices ?: emptySet()
      bonded.map { toNativeDevice(ctx, it) }.toTypedArray()
    }
  }

  @SuppressLint("MissingPermission")
  override fun startDiscovery(): Promise<Unit> {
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
      if (adapter.isDiscovering) {
        adapter.cancelDiscovery()
      }
      if (!adapter.startDiscovery()) {
        throw IllegalStateException(
          "[ESCPOS_ERR:INTERNAL_ERROR] Failed to start Bluetooth discovery"
        )
      }
    }
  }

  @SuppressLint("MissingPermission")
  override fun stopDiscovery(): Promise<Unit> {
    return Promise.async {
      val ctx = requireContext()
      val adapter = getAdapter(ctx) ?: return@async
      if (BluetoothPermissions.hasScanPermission(ctx) && adapter.isDiscovering) {
        adapter.cancelDiscovery()
      }
    }
  }

  @SuppressLint("MissingPermission")
  override fun connect(
    address: String,
    options: NativeConnectOptions
  ): Promise<NativePrinterDevice> {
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

      val device = adapter.getRemoteDevice(address)
      try {
        connection.connect(
          adapter = adapter,
          device = device,
          timeoutMs = options.timeoutMs.toLong(),
          insecure = options.insecure,
          autoRetry = options.autoRetry
        )
        val model = toNativeDevice(ctx, device)
        connectedListeners.forEach { it(model) }
        model
      } catch (e: Throwable) {
        val cause = unwrapExecutionError(e)
        connectionFailedListeners.forEach { it(address, cause.message ?: "Connection failed") }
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

  @SuppressLint("MissingPermission")
  override fun unpair(address: String): Promise<Unit> {
    return Promise.async {
      val ctx = requireContext()
      val adapter = requireAdapter(ctx)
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
      val device = adapter.getRemoteDevice(address)
      try {
        val removeBond = device.javaClass.getMethod("removeBond")
        removeBond.invoke(device)
      } catch (e: Throwable) {
        throw RuntimeException(
          "[ESCPOS_ERR:INTERNAL_ERROR] Failed to unpair device $address: ${e.message}",
          e
        )
      }
    }
  }

  override fun getConnectedDevice(): Promise<Variant_NullType_NativePrinterDevice> {
    return Promise.async {
      val ctx = requireContext()
      val dev = connection.currentDevice()
      if (dev == null) {
        Variant_NullType_NativePrinterDevice.create(NullType.NULL)
      } else {
        Variant_NullType_NativePrinterDevice.create(toNativeDevice(ctx, dev))
      }
    }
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

  override fun onDeviceFound(callback: (device: NativePrinterDevice) -> Unit): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    deviceFoundListeners.add(callback)
    return { deviceFoundListeners.remove(callback) }
  }

  override fun onDiscoveryFinished(callback: () -> Unit): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    discoveryFinishedListeners.add(callback)
    return { discoveryFinishedListeners.remove(callback) }
  }

  override fun onConnected(callback: (device: NativePrinterDevice) -> Unit): () -> Unit {
    connectedListeners.add(callback)
    return { connectedListeners.remove(callback) }
  }

  override fun onDisconnected(callback: (address: String) -> Unit): () -> Unit {
    disconnectedListeners.add(callback)
    return { disconnectedListeners.remove(callback) }
  }

  override fun onConnectionFailed(
    callback: (address: String, reason: String) -> Unit
  ): () -> Unit {
    connectionFailedListeners.add(callback)
    return { connectionFailedListeners.remove(callback) }
  }

  override fun onBluetoothStateChanged(callback: (enabled: Boolean) -> Unit): () -> Unit {
    NitroModules.applicationContext?.let { ensureRegistered(it) }
    stateChangedListeners.add(callback)
    return { stateChangedListeners.remove(callback) }
  }
}
