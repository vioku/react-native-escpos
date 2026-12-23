# Getting Started

[Docs Hub](./README.md) · **Getting Started** · [Next: Receipt Builder →](./receipt-builder.md)

---

## Requirements

- **Android API 24+** (Android 7.0 Nougat through Android 16 / API 36).
- **React Native New Architecture** with `react-native-nitro-modules` (`^0.37.2`).
- **16KB Page Size Ready** — prebuilt `libescpos_ffi.so` binaries for `arm64-v8a`, `armeabi-v7a`, `x86_64`, and `x86` are aligned to `0x4000` (16KB) for Google Play Android 15+ compliance.
- **No Rust toolchain required** for app developers.

---

## Installation

```bash
yarn add @vioku/react-native-escpos react-native-nitro-modules
# or
npm install @vioku/react-native-escpos react-native-nitro-modules
```

Then rebuild your Android app:

```bash
yarn android
# or
npm run android
# or
npx react-native run-android
```

---

## Android Permissions (API 24–36)

The library's `AndroidManifest.xml` automatically merges all required Bluetooth permissions:

| Android Version | API Level | Runtime Permission Requested |
| --- | --- | --- |
| Android 7 – 9 | 24 – 28 | `ACCESS_FINE_LOCATION` (for discovery; `BLUETOOTH`/`BLUETOOTH_ADMIN` are install-time normal permissions) |
| Android 10 – 11 | 29 – 30 | `ACCESS_FINE_LOCATION` (for discovery) |
| Android 12+ | 31 – 36 | `BLUETOOTH_SCAN` (with `neverForLocation` flag — GPS not required) + `BLUETOOTH_CONNECT` |

Call `Bluetooth.requestPermissions()` before scanning or connecting:

```ts
import { Bluetooth } from '@vioku/react-native-escpos';

async function ensureBluetoothReady(): Promise<boolean> {
  if (!Bluetooth.isSupported()) {
    return false;
  }

  const granted = await Bluetooth.requestPermissions();
  if (!granted) {
    return false;
  }

  const enabled = await Bluetooth.isEnabled();
  if (!enabled) {
    return Bluetooth.requestEnable(); // Shows system Android prompt
  }

  return true;
}
```

---

## Your First Print

```ts
import {
  Bluetooth,
  Escpos,
  EscposError,
  createBluetoothPrinter,
} from '@vioku/react-native-escpos';

async function printHello(macAddress: string) {
  try {
    const granted = await Bluetooth.requestPermissions();
    if (!granted) return;

    const printer = await createBluetoothPrinter(macAddress, {
      timeoutMs: 8000,
    });

    const receipt = Escpos.receipt({ paper: 58 })
      .text('HELLO WORLD', { align: 'center', bold: true, size: [2, 2] })
      .hr('-')
      .row('Item 1', 'Rp 15.000')
      .cut();

    await printer.print(receipt, { chunkSize: 512, delayMs: 10 });
    await printer.disconnect();
  } catch (err) {
    if (err instanceof EscposError) {
      console.error(err.code, err.message);
    }
  }
}
```

---

## Building From Source (Library Contributors Only)

Consumers never need this. If you are modifying the Rust crates in this repository:

```bash
# Build all 4 Android ABI shared libraries into android/src/main/jniLibs/
cd rust
cargo ndk --platform 24 -t arm64-v8a -t armeabi-v7a -t x86_64 -t x86 \
  -o ../android/src/main/jniLibs build --package escpos-ffi --release
```

Or opt in via Gradle:

```bash
ESCPOS_BUILD_FROM_SOURCE=1 yarn example android
```

---

[← Docs Hub](./README.md) · [Next: Receipt Builder →](./receipt-builder.md)
