# Troubleshooting & FAQ

[← API Reference](./api-reference.md) · [Docs Hub](./README.md)

---

Common build, connection, and printing issues on Android & iOS thermal printers and how to resolve them.

## 1. Gradle Error: `Project with path ':react-native-nitro-modules' could not be found`

**Cause:** `react-native-nitro-modules` is a `peerDependency` of `@vioku/react-native-escpos`. Package managers such as Yarn, Bun, and pnpm do not add peer dependencies to your app's `dependencies`, so React Native autolinking does not register `:react-native-nitro-modules` in Gradle.

**Fix:** Install `react-native-nitro-modules` directly in your app and rebuild Android:

```sh
yarn add react-native-nitro-modules
# or
npm install react-native-nitro-modules
# or
bun add react-native-nitro-modules
```

---

## 2. Does This Work in Expo Go?

**No.** Expo Go cannot load custom native modules (Nitro Modules, Kotlin Bluetooth code, or prebuilt Rust `.so` binaries). Use an **Expo Development Build** (`npx expo prebuild` + `npx expo run:android`, or EAS Build). See [Getting Started — Expo](./getting-started.md#expo).

---

## 3. Images or Long Receipts Print Corrupted / Cut Off

**Cause:** Budget thermal printers have small internal receive buffers (often 1–4 KB). Sending large raster payloads at full Bluetooth SPP speed overflows the printer's RAM.

**Fix:** Reduce `chunkSize` and add a small `delayMs` between chunks, and keep `maxBandHeight` at `256` (or `128`):

```ts
await printer.print(receipt, {
  chunkSize: 256, // or 512
  delayMs: 20,    // 10–30ms gives the printer time to drain its buffer
});
```

---

## 4. Japanese, Chinese, Korean, Hindi, Thai, or Arabic Prints as Garbled Text

**Cause:** Most thermal printers only ship with ASCII/Latin font ROMs (`cp437`/`cp1252`). Native text mode can only print characters stored in the printer's firmware.

**Fix:** Use `mode: 'raster'` in `ReceiptBuilder` (or `Escpos.rasterText()`), which renders text using Android `StaticLayout` / iOS `CoreText` into a `GS v 0` bitmap that prints on any thermal printer:

```ts
const receipt = await Escpos.receipt({ paper: 58 })
  .group({ mode: 'raster', fontSize: 24 }, (r) => {
    r.text('コーヒー 350円 ありがとう');
    r.text('कॉफी ₹150 धन्यवाद');
    r.text('قهوة عربية ١٥ ريال', { align: 'right' });
  })
  .cut()
  .build();
```

---

## 5. `connect()` Fails on Budget Thermal Printers (Android SPP)

**Cause:** Some budget printers reject standard secure RFCOMM pairing handshakes or take longer to wake from standby.

**Fix:** Ensure `autoRetry: true` (default) or connect directly with `insecure: true` on Android:

```ts
import { Platform } from 'react-native';
import { createBluetoothPrinter } from '@vioku/react-native-escpos';

async function connectSppWithFallback(address: string) {
  if (Platform.OS !== 'android') {
    return null;
  }
  return createBluetoothPrinter(address, {
    timeoutMs: 10_000,
    insecure: true,
    autoRetry: true,
  });
}
```

---

## 6. `Bluetooth.startDiscovery()` or `Ble.startScan()` Finds No Devices on Android 10–11 (API 29–30)

**Cause:** On Android 10 and 11, the OS requires **Location Services (GPS)** to be turned ON in device settings in addition to granting `ACCESS_FINE_LOCATION` for both Classic Bluetooth discovery and BLE scanning.

**Fix:**
- Prompt users on Android 10–11 to enable Location in device settings before calling `Bluetooth.startDiscovery()` or `Ble.startScan()`.
- On **Android 12+ (API 31+)**, Location is **not** required because this library declares `BLUETOOTH_SCAN` with `android:usesPermissionFlags="neverForLocation"`.

---

## 7. QR Code Does Not Print or Prints Blank

**Cause:** Some low-cost printers do not implement the native ESC/POS `GS ( k` QR command.

**Fix:** Switch to Rust raster QR mode:

```ts
r.qr('https://github.com/vioku/react-native-escpos', {
  size: 6,
  level: 'M',
  align: 'center',
  mode: 'raster',
});
```

---

## 8. Transparent PNG Logos Print as a Solid Black Box

**Cause:** Raw alpha pixels `(0, 0, 0, 0)` become black when grayscale conversion ignores the alpha channel.

**Fix:** This library defaults to `background: 'white'` to composite transparent PNGs onto white automatically. Make sure you have not overridden `background: 'black'`.

---

## 9. BLE Printer Fails to Connect (`No writable BLE characteristic found` or `status=133`)

**Cause:** Some BLE thermal printers expose vendor-specific GATT UUIDs outside the common thermal printer profiles (`18F0`/`2AF1`, `FFF0`/`FFF2`, `49535343-...`, `E7810A71-...`, `AE30`), or Android's BLE stack returns a transient `GATT_ERROR (133)`.

**Fix:**
- Keep `autoRetry: true` (default) to automatically retry once on GATT status `133`.
- Inspect your printer's GATT services (e.g. with nRF Connect) and pass explicit UUIDs:

```ts
const printer = await createBlePrinter(address, {
  serviceUuid: '000018f0-0000-1000-8000-00805f9b34fb',
  writeCharacteristicUuid: '00002af1-0000-1000-8000-00805f9b34fb',
  mtu: 512,
});
```

---

## 10. Wi-Fi / TCP Printer Does Not Print Until `disconnect()` Is Called

**Cause:** Many raw TCP port-9100 printers and print servers (such as PrtEasyServer or Windows raw print spoolers) buffer a print job until the client closes the TCP socket (TCP `FIN` / EOF).

**Fix:** Use the native one-shot helper **`Tcp.send()`**, which connects, flushes, and immediately closes the socket on every job:

```ts
await Tcp.send('192.168.1.100', receipt, { port: 9100, timeoutMs: 5000 });
```

If you use `createTcpPrinter()`, make sure `await printer.disconnect()` runs in `finally` after printing.

---

## 11. USB Printer Not Listed or `bulkTransfer` Times Out (Android Only)

**Cause:** Some vendor-specific USB printers do not advertise standard USB Printer Class (`0x07`), or large raster payloads exceed the default `5_000 ms` per-chunk `bulkTransfer` timeout.

**Fix:**
- Call `Usb.getDevices({ onlyPrinters: false })` to see all attached USB devices, and pass an explicit `interfaceIndex` if needed.
- Increase `timeoutMs` (e.g. `15_000`) when printing large raster images over USB:

```ts
import { Platform } from 'react-native';
import { createUsbPrinter } from '@vioku/react-native-escpos';

async function connectSlowUsbPrinter(deviceId: string) {
  if (Platform.OS !== 'android') {
    return null;
  }
  return createUsbPrinter(deviceId, {
    timeoutMs: 15_000,
  });
}
```

---

## 12. iOS `PERMISSION_DENIED` on BLE or Wi-Fi / LAN (TCP)

**Cause:**
- **BLE:** Missing `NSBluetoothAlwaysUsageDescription` in `Info.plist` or the user tapped *Don't Allow* on the iOS Bluetooth prompt. (Note: iOS Simulator has no BLE radio and returns `BLUETOOTH_UNSUPPORTED`.)
- **Wi-Fi / LAN:** Missing `NSLocalNetworkUsageDescription` or `NSBonjourServices` (`_pdl-datastream._tcp`) in `Info.plist`, or *Local Network* is disabled for the app in iOS Settings (code `-65570`).

**Fix:**
- Add the required keys to `Info.plist` / Expo `app.json` as shown in [Getting Started — iOS Permissions](./getting-started.md#ios-permissions-infoplist), rebuild the iOS app, and verify permissions under **Settings → Privacy & Security → Bluetooth / Local Network**.

---

## FAQ

- **Do app developers need Rust installed?**
  No. Prebuilt Android `libescpos_ffi.so` binaries (`arm64-v8a`, `armeabi-v7a`, `x86_64`, `x86`) and iOS `EscposFfi.xcframework` (`arm64` device + `arm64`/`x86_64` simulator) are bundled inside the npm package.
- **Why does `npmgraph` or my package manager mention `peerDependencies`?**
  `react`, `react-native`, and `react-native-nitro-modules` are intentionally declared as `peerDependencies` so your app provides a single shared native/JS instance without duplicate module conflicts.
- **Why is there no `Bluetooth.disable()` method?**
  Android 13 (API 33+) deprecated and restricted silent Bluetooth disabling by third-party apps, and iOS does not allow apps to toggle Bluetooth programmatically.

---

[← API Reference](./api-reference.md) · [Docs Hub](./README.md)
