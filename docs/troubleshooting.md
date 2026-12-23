# Troubleshooting & FAQ

[← API Reference](./api-reference.md) · [Docs Hub](./README.md)

---

Common build, connection, and printing issues on Android thermal printers and how to resolve them.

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

**Fix:** Use `mode: 'raster'` in `ReceiptBuilder` (or `Escpos.rasterText()`), which renders text using Android's native `StaticLayout` into a `GS v 0` bitmap that prints on any thermal printer:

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

## 5. `connect()` Fails on Budget Thermal Printers

**Cause:** Some budget printers reject standard secure RFCOMM pairing handshakes or take longer to wake from standby.

**Fix:** Ensure `autoRetry: true` (default) or connect directly with `insecure: true`:

```ts
const printer = await createBluetoothPrinter(address, {
  timeoutMs: 10_000,
  insecure: true,
  autoRetry: true,
});
```

---

## 6. `startDiscovery()` Finds No Devices on Android 10–11 (API 29–30)

**Cause:** On Android 10 and 11, the OS requires **Location Services (GPS)** to be turned ON in device settings in addition to granting `ACCESS_FINE_LOCATION`.

**Fix:**
- Prompt users on Android 10–11 to enable Location in device settings before scanning.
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

## FAQ

- **Do app developers need Rust installed?**
  No. Prebuilt `libescpos_ffi.so` binaries for `arm64-v8a`, `armeabi-v7a`, `x86_64`, and `x86` are bundled inside the npm package.
- **Why does `npmgraph` or my package manager mention `peerDependencies`?**
  `react`, `react-native`, and `react-native-nitro-modules` are intentionally declared as `peerDependencies` so your app provides a single shared native/JS instance without duplicate module conflicts.
- **Why is there no `Bluetooth.disable()` method?**
  Android 13 (API 33+) deprecated and restricted silent Bluetooth disabling by third-party apps.

---

[← API Reference](./api-reference.md) · [Docs Hub](./README.md)
