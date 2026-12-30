<div align="center">

<img src="./docs/assets/banner.webp" alt="@vioku/react-native-escpos — React Native ESC/POS & TSC Thermal Printer Library" width="100%" />

# @vioku/react-native-escpos

[![npm version](https://img.shields.io/npm/v/@vioku/react-native-escpos.svg)](https://www.npmjs.com/package/@vioku/react-native-escpos)
[![CI](https://github.com/vioku/react-native-escpos/actions/workflows/ci.yml/badge.svg)](https://github.com/vioku/react-native-escpos/actions/workflows/ci.yml)
[![android](https://img.shields.io/badge/Android-API%2024%2B-3DDC84?logo=android&logoColor=white)](./docs/getting-started.md)
[![ios](https://img.shields.io/badge/iOS-15.1%2B-000000?logo=apple&logoColor=white)](./docs/getting-started.md)
[![nitro](https://img.shields.io/badge/React%20Native-Nitro%20Modules-61DAFB?logo=react&logoColor=black)](https://nitro.margelo.com/)
[![rust](https://img.shields.io/badge/core-Rust%20(Prebuilt%20Android%20%2B%20iOS)-DEA584?logo=rust&logoColor=black)](./docs/getting-started.md)
[![16kb](https://img.shields.io/badge/Android%2015%2B-16KB%20Page%20Aligned-0A7EA4)](./docs/getting-started.md)
[![license](https://img.shields.io/github/license/vioku/react-native-escpos.svg)](./LICENSE)

React Native thermal printer library for **ESC/POS receipts**, **TSC / TSPL labels**, and **BLE (GATT), Wi-Fi / LAN (TCP/IP), Android Bluetooth Classic (SPP), & USB / OTG** — built on **React Native New Architecture (Nitro Modules)** with a **Rust encoding core**.

</div>

The Rust core (`escpos-core`) ships as prebuilt binaries for **Android** (4 ABIs, 16KB page-aligned `.so`) and **iOS** (`EscposFfi.xcframework`, `arm64` device + `arm64`/`x86_64` simulator), so app developers do **not** need a Rust toolchain installed. Compatible with standard ESC/POS and TSPL/TSC 58mm and 80mm thermal printers over **BLE (GATT)** and **Wi-Fi / LAN (raw TCP port 9100)** on both **Android & iOS**, plus **Bluetooth Classic (SPP)** and **USB Host / OTG** on **Android**.

---

## Platform Support Matrix

### Encoding Engine

| Feature | Android<br>(API 24+) | iOS<br>(15.1+) |
| --- | :---: | :---: |
| ESC/POS Commands, Tables, QR, Barcodes<br>(`Rust FFI`) | ✅ | ✅ |
| TSC / TSPL Labels<br>(`Rust FFI`) | ✅ | ✅ |
| PNG/JPEG Image Decode & Dithering<br>(`Rust FFI`) | ✅ | ✅<br>*(byte-identical)* |
| Universal Raster Text — CJK / RTL / Color Emoji | ✅<br>*(StaticLayout)* | ✅<br>*(CoreText)* |

### Connection / Transports

| Connection | Android<br>(API 24+) | iOS<br>(15.1+) |
| --- | :---: | :---: |
| Bluetooth Low Energy<br>(BLE GATT) | ✅ | ✅<br>*(CoreBluetooth)* |
| Wi-Fi / LAN<br>(TCP/IP + mDNS / Subnet Scan) | ✅ | ✅<br>*(Network.framework + Bonjour)* |
| Bluetooth Classic<br>(SPP) | ✅ | ❌ |
| USB Host / OTG | ✅ | ❌ |
| Custom `PrinterTransport` adapter | ✅ | ✅ |

---

## Key Features

- **Prebuilt Rust core (no Rust setup for consumers)** — ships 16KB-aligned `libescpos_ffi.so` for 4 Android ABIs (~3.5 MB total) and `EscposFfi.xcframework` for iOS device + simulator (~3.6 MB total).
- **Fluent Receipt Builder** — compose receipts with `.group()`, `.each()`, `.if()`, scoped style defaults, tables, QR codes, barcodes, and reusable templates.
- **Native & Universal Multilingual Text** — supports printer ROM encodings (`cp437`, `cp850`, `cp1252`, `gbk`, `shift_jis`, `utf8`, `auto`) and `mode: 'raster'` via Android `StaticLayout` / iOS `CoreText` (with 4×4 Bayer dithering for Color Emoji and physical RTL alignment parity) for Japanese, Chinese, Korean, Hindi, Thai, Arabic, and Emoji on printers without CJK/Unicode ROMs.
- **Image Dithering & Caching** — `Escpos.prepareImage()` decodes PNG/JPEG once (`threshold`, `floyd-steinberg`, `atkinson`) with alpha-to-white compositing and vertical `GS v 0` raster banding.
- **Cross-Platform BLE & Wi-Fi/TCP + Android SPP & USB Built-In** — **BLE (GATT)** on Android & iOS (3-tier auto-discovery for any printer UUID, CoreBluetooth backpressure, ATT MTU sizing, reconnect by saved UUID when known to iOS CoreBluetooth), **Wi-Fi / LAN (TCP/IP)** on Android & iOS (multi-printer concurrent sockets, native one-shot `Tcp.send()` with graceful FIN, Bonjour/NSD mDNS + multi-port `/24` LAN discovery), plus **Bluetooth Classic (SPP)** and **USB Host / OTG** on Android.
- **TSC / TSPL Label Encoding** — declarative `Tsc.label()` builder for text, QR, barcodes, inverted-polarity `BITMAP` images, boxes, bars, erase, and reverse regions.
- **Transport-Agnostic Facade** — decoupled `PrinterTransport` interface for unit testing or custom transport adapters.
- **Optional React Hooks** — `@vioku/react-native-escpos/react` (`useBleState`, `useBleScan`, `useBlePrinter`, `useTcpScan`, `useTcpPrinter`, `useBluetoothState`, `useBluetoothScan`, `usePrinter`, `useUsbDevices`, `useUsbPrinter`).

---

## Requirements

| Requirement | Supported / Minimum |
| --- | --- |
| Platform | **Android** API 24–36 (full engine + SPP, BLE, TCP, USB)<br>**iOS** 15.1+ (full engine + BLE GATT & Wi-Fi/LAN TCP) |
| React Native | New Architecture (Nitro min RN 0.75+, tested on 0.89)<br>`react-native-nitro-modules` (`^0.37.2`) |
| Expo | Development Build (`npx expo prebuild` / EAS Build)<br>**Expo Go is not supported** |
| Rust toolchain | **Not required** for consumers (only needed when developing this library from source) |

---

## Installation

### React Native CLI

```sh
yarn add @vioku/react-native-escpos react-native-nitro-modules
# or
npm install @vioku/react-native-escpos react-native-nitro-modules
# or
bun add @vioku/react-native-escpos react-native-nitro-modules
```

For **iOS**, install CocoaPods dependencies:

```sh
cd ios && pod install
# or, if your project uses Bundler:
cd ios && bundle exec pod install
```

### Expo

```sh
npx expo install @vioku/react-native-escpos react-native-nitro-modules
npx expo prebuild
```

> [!NOTE]
> Expo requires a **Development Build** (`npx expo run:android`, `npx expo run:ios`, or EAS Build). **Expo Go is not supported** because this package contains custom native Nitro Modules and prebuilt Rust binaries.

- **Android:** Autolinking and Bluetooth manifest permissions (API 24–36, including `neverForLocation` on Android 12+) are configured automatically.
- **iOS:** Declare `NSBluetoothAlwaysUsageDescription` (for BLE) and `NSLocalNetworkUsageDescription` + `NSBonjourServices` (`_pdl-datastream._tcp`, for Wi-Fi / LAN TCP) in your app's `Info.plist`. See [Getting Started — iOS Setup & Permissions](./docs/getting-started.md#ios-permissions-infoplist) for copy-pasteable `Info.plist` and Expo `app.json` snippets.

---

## Quick Example

```ts
import { Platform } from 'react-native';
import {
  Ble,
  Bluetooth,
  Escpos,
  createBlePrinter,
  createBluetoothPrinter,
} from '@vioku/react-native-escpos';

async function printSampleReceipt(printerAddress: string): Promise<void> {
  // 1. Request Bluetooth permissions (Android API 24–36 or iOS CoreBluetooth)
  const granted =
    Platform.OS === 'android'
      ? await Bluetooth.requestPermissions()
      : await Ble.requestPermissions();
  if (!granted) {
    throw new Error('Bluetooth permission denied');
  }

  // 2. Connect: Classic SPP on Android (MAC) or BLE GATT on iOS (peripheral UUID)
  const printer =
    Platform.OS === 'android'
      ? await createBluetoothPrinter(printerAddress, { timeoutMs: 8000 })
      : await createBlePrinter(printerAddress, { timeoutMs: 10_000 });

  try {
    // 3. Build & print a receipt (same Rust engine on both Android & iOS)
    const receipt = Escpos.receipt({ paper: 58 })
      .group({ align: 'center' }, (r) => {
        r.text('TOKO MAJU', { bold: true, size: [2, 2] });
        r.text('Jl. Sudirman No. 10');
      })
      .hr('=')
      .row('Kopi Susu x2', 'Rp 36.000')
      .row('TOTAL', 'Rp 36.000', { bold: true })
      .qr('https://github.com/vioku/react-native-escpos', { mode: 'raster' })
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
}
```

> Using **BLE**, **Wi-Fi / LAN (TCP)**, or **USB / OTG**? Use `createBlePrinter()`, `Tcp.send('192.168.1.100', receipt)` / `createTcpPrinter()`, or `createUsbPrinter(device.id)` — see [Bluetooth & Transports](./docs/bluetooth-and-transport.md).

---

## Documentation

| Section | Guide | Description |
| --- | --- | --- |
| Overview | [**Documentation Hub**](./docs/README.md) | Architecture overview and full guide index |
| Getting Started | [**Getting Started**](./docs/getting-started.md) | Requirements, React Native CLI & Expo setup, Android permissions, and first print |
| Printing Guides | [**Receipt Builder**](./docs/receipt-builder.md) | Text formatting, `.group()`, `.each()`, `.if()`, rows, tables, QR, barcodes, `.build()` vs `.buildSync()` |
| Printing Guides | [**Multilingual & Images**](./docs/multilingual-and-images.md) | Native code pages, raster text (JP/CN/KR/HI/TH/AR), `prepareImage()`, dithering, and banding |
| Core Concepts | [**Bluetooth & Transports**](./docs/bluetooth-and-transport.md) | Bluetooth Classic (SPP), BLE (GATT), Wi-Fi / LAN (TCP/IP), USB / OTG, discovery, lifecycle, `read()`, and custom transports |
| Printing Guides | [**TSC Labels**](./docs/tsc-labels.md) | Printing thermal sticker labels with `Tsc.label()` |
| Hooks | [**React Hooks**](./docs/react-hooks.md) | `useBleState`, `useBleScan`, `useBlePrinter`, `useTcpScan`, `useTcpPrinter`, `useBluetoothState`, `useBluetoothScan`, `usePrinter`, `useUsbDevices`, and `useUsbPrinter` |
| API Reference | [**API Reference**](./docs/api-reference.md) | Complete exports, signatures, option tables, types, and `EscposErrorCode` reference |
| Resources | [**Troubleshooting & FAQ**](./docs/troubleshooting.md) | Build issues, chunking, non-Latin scripts, pairing, Android 10–11 discovery, and QR fallback |

---

## Limitations

- **Bluetooth Classic (SPP) and USB Host/OTG are Android-only** — Apple restricts Classic Bluetooth SPP to MFi-certified hardware (`ExternalAccessory`) and does not expose raw USB Host bulk transfers to standard iOS apps. On iOS, use **BLE (GATT)** (`Ble` / `createBlePrinter`), **Wi-Fi / LAN (TCP/IP)** (`Tcp` / `createTcpPrinter`), or a custom [`PrinterTransport`](./docs/bluetooth-and-transport.md#custom-printertransport) adapter.
- **Native text encoding depends on printer firmware ROM** — use `mode: 'raster'` or `Escpos.rasterText()` for scripts not present in the printer's ROM.
- **Silent Bluetooth toggling is restricted by mobile OSes** — Android 13+ removed `Bluetooth.disable()`, and iOS does not allow apps to toggle the Bluetooth radio programmatically (`Ble.requestEnable()` returns `Ble.isEnabled()` on iOS).

---

## Contributing & License

See [CONTRIBUTING.md](./CONTRIBUTING.md) for local Rust, Android, and TypeScript development instructions, and [GitHub Releases](https://github.com/vioku/react-native-escpos/releases) for the changelog.

Licensed under the [MIT License](./LICENSE).
