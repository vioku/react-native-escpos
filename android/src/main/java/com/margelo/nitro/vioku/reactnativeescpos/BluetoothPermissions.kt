package com.margelo.nitro.vioku.reactnativeescpos

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.modules.core.PermissionAwareActivity
import com.facebook.react.modules.core.PermissionListener
import com.margelo.nitro.core.Promise
import java.util.concurrent.atomic.AtomicInteger

/**
 * Android API 24–36 Bluetooth runtime permission helper following official
 * Android Bluetooth permission guidelines:
 *
 * - API 31+ (Android 12+): `BLUETOOTH_SCAN` (with `neverForLocation`) + `BLUETOOTH_CONNECT`
 * - API 29–30 (Android 10–11): `ACCESS_FINE_LOCATION` (required for discovery)
 * - API 24–28 (Android 7–9): `ACCESS_FINE_LOCATION` (or `ACCESS_COARSE_LOCATION` for discovery;
 *   `BLUETOOTH`/`BLUETOOTH_ADMIN` are install-time normal permissions)
 */
internal object BluetoothPermissions {
  private val nextRequestCode = AtomicInteger(42000)

  fun requiredPermissions(): Array<String> {
    return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
      arrayOf(
        Manifest.permission.BLUETOOTH_SCAN,
        Manifest.permission.BLUETOOTH_CONNECT
      )
    } else {
      arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
    }
  }

  fun hasAllPermissions(context: Context): Boolean {
    return requiredPermissions().all { perm ->
      ContextCompat.checkSelfPermission(context, perm) == PackageManager.PERMISSION_GRANTED
    }
  }

  fun hasConnectPermission(context: Context): Boolean {
    return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
      ContextCompat.checkSelfPermission(
        context,
        Manifest.permission.BLUETOOTH_CONNECT
      ) == PackageManager.PERMISSION_GRANTED
    } else {
      true
    }
  }

  fun hasScanPermission(context: Context): Boolean {
    return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
      ContextCompat.checkSelfPermission(
        context,
        Manifest.permission.BLUETOOTH_SCAN
      ) == PackageManager.PERMISSION_GRANTED
    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
      ContextCompat.checkSelfPermission(
        context,
        Manifest.permission.ACCESS_FINE_LOCATION
      ) == PackageManager.PERMISSION_GRANTED
    } else {
      ContextCompat.checkSelfPermission(
        context,
        Manifest.permission.ACCESS_FINE_LOCATION
      ) == PackageManager.PERMISSION_GRANTED ||
        ContextCompat.checkSelfPermission(
          context,
          Manifest.permission.ACCESS_COARSE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
    }
  }

  fun requestAllPermissions(
    reactContext: ReactApplicationContext,
    promise: Promise<Boolean>
  ) {
    val missing = requiredPermissions().filter { perm ->
      ContextCompat.checkSelfPermission(reactContext, perm) != PackageManager.PERMISSION_GRANTED
    }

    if (missing.isEmpty()) {
      promise.resolve(true)
      return
    }

    val activity = reactContext.currentActivity as? PermissionAwareActivity
    if (activity == null) {
      promise.reject(
        IllegalStateException(
          "[ESCPOS_ERR:PERMISSION_DENIED] No active PermissionAwareActivity to request Bluetooth permissions"
        )
      )
      return
    }

    val requestCode = nextRequestCode.incrementAndGet()
    val listener = PermissionListener { code, _, grantResults ->
      if (code != requestCode) {
        return@PermissionListener false
      }
      val allGranted = grantResults.isNotEmpty() &&
        grantResults.all { it == PackageManager.PERMISSION_GRANTED }
      promise.resolve(allGranted)
      true
    }

    try {
      activity.requestPermissions(missing.toTypedArray(), requestCode, listener)
    } catch (e: Throwable) {
      promise.reject(
        RuntimeException(
          "[ESCPOS_ERR:PERMISSION_DENIED] Failed to request Bluetooth permissions: ${e.message}",
          e
        )
      )
    }
  }
}
