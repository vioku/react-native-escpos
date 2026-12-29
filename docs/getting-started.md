# Getting Started

[Docs Hub](./README.md) · **Getting Started** · [Next: Receipt Builder →](./receipt-builder.md)

---

## Requirements

- **Platform:**
  - **Android:** API 24 (Android 7.0) through API 36 (Android 16) — full encoding engine + all 4 built-in transports (BLE, TCP, SPP, USB).
  - **iOS:** iOS 15.1+ — full encoding engine (`Escpos`, `ReceiptBuilder`, `Tsc`, `prepareImage`, `prepareText`, `rasterText`) via prebuilt `EscposFfi.xcframework` + Swift CoreText, plus built-in **BLE (GATT)** (`CoreBluetooth`) and **Wi-Fi / LAN (TCP/IP)** (`Network.framework` + Bonjour mDNS) transports.
- **React Native:** New Architecture enabled with `react-native-nitro-modules` (`^0.37.2`) installed as a direct dependency in your app (Nitro Modules minimum is React Native `0.75+`, Xcode 16.4+ / Swift 5.9+ on iOS, `compileSdk` 34+ / NDK 27+ on Android; CI-tested on React Native `0.89`).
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

React Native autolinking automatically links the native modules on both platforms (and merges Android Bluetooth permissions from `AndroidManifest.xml`).

For **iOS**, install CocoaPods dependencies (autolinks `ViokuReactNativeEscpos`, `EscposFfi.xcframework`, and `PrivacyInfo.xcprivacy`):

```sh
cd ios && pod install
# or, if your project uses Bundler:
cd ios && bundle exec pod install
```

Rebuild your app:

```sh
# Android
yarn android

# iOS (add Info.plist keys below first for BLE / Wi-Fi TCP)
yarn ios
```

### Expo

> [!IMPORTANT]
> **Expo Go is not supported** because this library includes custom native Nitro Modules and prebuilt Rust binaries. Use an **Expo Development Build** (`npx expo run:android`, `npx expo run:ios`, or EAS Build).

1. Install both packages:

   ```sh
   npx expo install @vioku/react-native-escpos react-native-nitro-modules
   ```

2. For iOS BLE / Wi-Fi printing, add the `ios.infoPlist` keys in `app.json` (see [iOS Permissions (`Info.plist`)](#ios-permissions-infoplist) below), then run prebuild:

   ```sh
   npx expo prebuild
   ```

3. Build and run your development build:

   ```sh
   npx expo run:android
   # or
   npx expo run:ios
   ```

No extra Expo config plugin is required for Android — Bluetooth permissions are merged automatically via the library's `AndroidManifest.xml`.

---

## iOS Permissions (`Info.plist`)

Declare the privacy keys below in your iOS app's `Info.plist` (or `expo.ios.infoPlist` in `app.json` for Expo) for the transports you use:

| Key | Required For | Notes |
| --- | --- | --- |
| `NSBluetoothAlwaysUsageDescription` | **BLE (GATT)** | Required by iOS 13+. The library performs a pre-flight check and rejects with `PERMISSION_DENIED` instead of crashing if missing. |
| `NSLocalNetworkUsageDescription` | **Wi-Fi / LAN (TCP/IP)** | Required by iOS 14+ to connect to LAN IPs (`192.168.x.x`), probe subnets, or browse Bonjour. |
| `NSBonjourServices` | **LAN mDNS Discovery** | Must include `_pdl-datastream._tcp` so `Tcp.startScan({ useMdns: true })` can resolve friendly printer names. |
| `UIBackgroundModes` *(optional)* | **Background BLE Printing** | Add `bluetooth-central` only if your app prints or keeps BLE sessions active while backgrounded; otherwise iOS suspends the app on background transition. |

### `ios/<YourApp>/Info.plist`

```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>Used to discover and print to Bluetooth Low Energy (BLE) thermal printers.</string>
<key>NSLocalNetworkUsageDescription</key>
<string>Used to discover and print to Wi-Fi and LAN thermal printers on your local network.</string>
<key>NSBonjourServices</key>
<array>
  <string>_pdl-datastream._tcp</string>
</array>
```

### Expo `app.json`

```json
{
  "expo": {
    "ios": {
      "infoPlist": {
        "NSBluetoothAlwaysUsageDescription": "Used to discover and print to Bluetooth Low Energy (BLE) thermal printers.",
        "NSLocalNetworkUsageDescription": "Used to discover and print to Wi-Fi and LAN thermal printers on your local network.",
        "NSBonjourServices": ["_pdl-datastream._tcp"]
      }
    }
  }
}
```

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
> - **USB / OTG:** Uses Android's per-device USB permission dialog automatically via `Usb.connect()` / `createUsbPrinter()` — see [USB Host and OTG](./bluetooth-and-transport.md#usb-host-and-otg-android-only).

Always check platform & hardware support, request permissions, and ensure Bluetooth is enabled before scanning or connecting:

```ts
import { Platform } from 'react-native';
import { Ble, Bluetooth } from '@vioku/react-native-escpos';

async function ensureBluetoothReady(): Promise<boolean> {
  // Bluetooth Classic (SPP) is Android-only; use Ble on iOS (or cross-platform)
  const adapter = Platform.OS === 'android' ? Bluetooth : Ble;

  if (!adapter.isSupported()) {
    return false;
  }

  const granted = await adapter.requestPermissions();
  if (!granted) {
    return false;
  }

  const enabled = await adapter.isEnabled();
  if (!enabled) {
    // Opens system enable prompt on Android; returns current adapter state on iOS
    return adapter.requestEnable();
  }

  return true;
}
```

---

## Your First Print

Always wrap printing in `try / finally` so the printer connection is closed cleanly even if writing fails:

```ts
import { Platform } from 'react-native';
import {
  Ble,
  Bluetooth,
  Escpos,
  EscposError,
  createBlePrinter,
  createBluetoothPrinter,
} from '@vioku/react-native-escpos';

async function printFirstReceipt(printerAddress: string): Promise<void> {
  try {
    const granted =
      Platform.OS === 'android'
        ? await Bluetooth.requestPermissions()
        : await Ble.requestPermissions();
    if (!granted) {
      return;
    }

    // Android SPP uses MAC address; iOS BLE uses the CoreBluetooth peripheral UUID
    const printer =
      Platform.OS === 'android'
        ? await createBluetoothPrinter(printerAddress, { timeoutMs: 8000 })
        : await createBlePrinter(printerAddress, { timeoutMs: 10_000 });

    try {
      const receipt = Escpos.receipt({ paper: 58 })
        .text('HELLO WORLD', { align: 'center', bold: true, size: [2, 2] })
        .hr('-')
        .row('Item 1', 'Rp 15.000')
        .cut({ feedLines: 3 });

      await printer.print(
        receipt,
        Platform.OS === 'android'
          ? { chunkSize: 512, delayMs: 10 }
          : { delayMs: 5 }
      );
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
