# Getting Started

[Docs Hub](./README.md) · **Getting Started** · [Next: Receipt Builder →](./receipt-builder.md)

---

## Requirements

- **Platform:**
  - **Android:** API 24 (Android 7.0) through API 36 (Android 16) — full encoding engine + all 4 built-in transports (SPP, BLE, TCP, USB).
  - **iOS:** iOS 15.1+ — full encoding engine (`Escpos`, `ReceiptBuilder`, `Tsc`, `prepareImage`, `prepareText`, `rasterText`) via prebuilt `EscposFfi.xcframework` + Swift CoreText; built-in BLE & TCP transports are planned next.
- **React Native:** New Architecture enabled, with `react-native-nitro-modules` (`^0.37.2`) installed as a direct dependency in your app.
- **16KB Page Size Ready:** Prebuilt `libescpos_ffi.so` binaries for `arm64-v8a`, `armeabi-v7a`, `x86_64`, and `x86` are 16KB (`0x4000`) aligned for Google Play Android 15+ compliance.
- **No Rust toolchain required** for app developers.

---

## Installation

`@vioku/react-native-escpos` declares `react-native-nitro-modules` as a `peerDependency`. Both packages must be listed in your app's `dependencies` so React Native Android autolinking registers the `:react-native-nitro-modules` Gradle project.

### React Native CLI

Install both packages using your package manager:

```sh
yarn add @vioku/react-native-escpos react-native-nitro-modules
# or
npm install @vioku/react-native-escpos react-native-nitro-modules
# or
bun add @vioku/react-native-escpos react-native-nitro-modules
```

React Native autolinking automatically links both Android native modules and merges the required Bluetooth permissions from `AndroidManifest.xml`.

Rebuild your Android app:

```sh
yarn android
# or
npm run android
# or
bun run android
```

> [!NOTE]
> **iOS:** Run `pod install` inside `ios/` (or `bundle exec pod install`) to autolink `ViokuReactNativeEscpos`, `EscposFfi.xcframework`, and `PrivacyInfo.xcprivacy`. All encoding APIs (`Escpos`, `ReceiptBuilder`, `Tsc`, `prepareImage`, `prepareText`, `rasterText`) work immediately on iOS 15.1+; built-in iOS BLE/TCP transports are coming in a subsequent release.

### Expo

> [!IMPORTANT]
> **Expo Go is not supported** because this library includes custom native Nitro Modules and prebuilt Rust `.so` binaries. Use an **Expo Development Build** (`npx expo run:android` or EAS Build).

1. Install both packages:

   ```sh
   npx expo install @vioku/react-native-escpos react-native-nitro-modules
   ```

2. Generate the native Android project (if using Continuous Native Generation / Prebuild):

   ```sh
   npx expo prebuild
   ```

3. Build and run your Android development build:

   ```sh
   npx expo run:android
   ```

No extra Expo config plugin is required for Android — Bluetooth permissions are merged automatically via the library's `AndroidManifest.xml`.

---

## Android Permissions (API 24–36)

The library's `AndroidManifest.xml` automatically merges all required Bluetooth permissions for API 24–36. Both **Bluetooth Classic (`Bluetooth.requestPermissions()`)** and **BLE (`Ble.requestPermissions()`)** share the exact same runtime permission helper and requirements:

| Android Version | API Level | Runtime Permission Requested by `Bluetooth` / `Ble` |
| --- | --- | --- |
| Android 7 – 9 | 24 – 28 | `ACCESS_FINE_LOCATION` (for discovery / BLE scan; `BLUETOOTH` / `BLUETOOTH_ADMIN` are install-time normal permissions) |
| Android 10 – 11 | 29 – 30 | `ACCESS_FINE_LOCATION` (Location Services must also be ON for discovery / BLE scan) |
| Android 12+ | 31 – 36 | `BLUETOOTH_SCAN` (declared with `neverForLocation` — GPS not required) + `BLUETOOTH_CONNECT` |

> [!TIP]
> - **BLE:** See [Bluetooth & Transports — BLE](./bluetooth-and-transport.md#bluetooth-low-energy-ble).
> - **Wi-Fi / LAN (TCP/IP):** No runtime permissions required (`INTERNET` and `ACCESS_NETWORK_STATE` are install-time normal permissions) — see [Wi-Fi and LAN (TCP/IP)](./bluetooth-and-transport.md#wi-fi-and-lan-tcpip).
> - **USB / OTG:** Uses Android's per-device USB permission dialog automatically via `Usb.connect()` / `createUsbPrinter()` — see [USB Host and OTG](./bluetooth-and-transport.md#usb-host-and-otg).

Always check hardware support, request permissions, and ensure Bluetooth is enabled before scanning or connecting:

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
    return Bluetooth.requestEnable(); // Opens Android system prompt
  }

  return true;
}
```

---

## Your First Print

Always wrap printing in `try / finally` so the Bluetooth SPP socket is closed cleanly even if writing fails:

```ts
import {
  Bluetooth,
  Escpos,
  EscposError,
  createBluetoothPrinter,
} from '@vioku/react-native-escpos';

async function printFirstReceipt(macAddress: string): Promise<void> {
  try {
    const granted = await Bluetooth.requestPermissions();
    if (!granted) {
      return;
    }

    const printer = await createBluetoothPrinter(macAddress, {
      timeoutMs: 8000,
    });

    try {
      const receipt = Escpos.receipt({ paper: 58 })
        .text('HELLO WORLD', { align: 'center', bold: true, size: [2, 2] })
        .hr('-')
        .row('Item 1', 'Rp 15.000')
        .cut({ feedLines: 3 });

      await printer.print(receipt, { chunkSize: 512, delayMs: 10 });
    } finally {
      await printer.disconnect();
    }
  } catch (err) {
    if (err instanceof EscposError) {
      console.error(`[${err.code}] ${err.message}`);
    } else {
      throw err;
    }
  }
}
```

---

## Building From Source (Library Contributors Only)

Consumers never need this. If you are modifying the Rust crates in this repository:

```sh
# Build all 4 Android ABI shared libraries into android/src/main/jniLibs/
cd rust
cargo ndk --platform 24 -t arm64-v8a -t armeabi-v7a -t x86_64 -t x86 \
  -o ../android/src/main/jniLibs build --package escpos-ffi --release

# On macOS, rebuild the iOS XCFramework (arm64 device + arm64/x86_64 simulator)
cd ..
yarn build:rust:ios
```

Or opt in via Gradle:

```sh
ESCPOS_BUILD_FROM_SOURCE=1 yarn example android
```

---

[Docs Hub](./README.md) · **Getting Started** · [Next: Receipt Builder →](./receipt-builder.md)
