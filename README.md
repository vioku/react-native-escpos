# @vioku/react-native-escpos

[![npm version](https://img.shields.io/npm/v/@vioku/react-native-escpos.svg)](https://www.npmjs.com/package/@vioku/react-native-escpos)
[![CI](https://github.com/vioku/react-native-escpos/actions/workflows/ci.yml/badge.svg)](https://github.com/vioku/react-native-escpos/actions/workflows/ci.yml)
[![platform](https://img.shields.io/badge/platform-Android%20(API%2024%2B)-3DDC84?logo=android&logoColor=white)](./docs/getting-started.md)
[![nitro](https://img.shields.io/badge/React%20Native-Nitro%20Modules-61DAFB?logo=react&logoColor=black)](https://nitro.margelo.com/)
[![rust](https://img.shields.io/badge/core-Rust%20(Prebuilt%204%20ABIs)-DEA584?logo=rust&logoColor=black)](./docs/getting-started.md)
[![16kb](https://img.shields.io/badge/Android%2015%2B-16KB%20Page%20Aligned-0A7EA4)](./docs/getting-started.md)
[![license](https://img.shields.io/github/license/vioku/react-native-escpos.svg)](./LICENSE)

Modern, high-performance **React Native thermal printer** library for **ESC/POS receipts**, **TSC / TSPL labels**, and **Android Bluetooth Classic (SPP)** — built for **React Native New Architecture (Nitro Modules)** and POS apps.

Powered by a **Rust core** (`escpos-core`, shipped as prebuilt 16KB-aligned `.so` binaries for all 4 Android ABIs — **no Rust toolchain required** for consumers) and a **Kotlin Nitro Module** for reliable Android Bluetooth I/O on 58mm and 80mm thermal printers (Epson, Xprinter, Sunmi, RPP02N, Eppos, Panda, Zywell, TSC, and generic ESC/POS printers).

> [!NOTE]
> **Still Under Active Development:** This library currently supports **Android (API 24+)** only. **iOS support is planned for a future release.**

---

## Highlights

- **Zero Rust setup for consumers** — ships prebuilt `libescpos_ffi.so` for `arm64-v8a`, `armeabi-v7a`, `x86_64`, and `x86` (~3.4 MB total, ~875 KB for `arm64-v8a`).
- **Fluent Receipt Builder** — write clean, maintainable receipts with `.group()`, `.each()`, `.if()`, scoped styles, and reusable templates.
- **Universal Multilingual Printing** — fast native printer ROM encodings (`cp437`, `cp850`, `cp1252`, `gbk`, `shift_jis`, `utf8`) **plus** `mode: 'raster'` for Japanese, Chinese, Korean, Hindi, Thai, Arabic (RTL), and Emoji on *any* budget thermal printer.
- **Image Caching & Dithering** — `Escpos.prepareImage()` decodes and dithers logos once (`threshold`, `floyd-steinberg`, `atkinson`) with alpha-to-white compositing and vertical raster banding.
- **Reliable Android Bluetooth (API 24–36)** — automatic API-level permissions (`neverForLocation` on Android 12+), connect timeout, secure/insecure RFCOMM fallback, serialized write queue, and chunked flow control.
- **Transport-Agnostic** — decoupled `PrinterTransport` interface for easy Jest mocking or custom TCP/LAN, USB, and BLE transports.
- **Optional React Hooks** — `@vioku/react-native-escpos/react` (`useBluetoothState`, `useBluetoothScan`, `usePrinter`).

---

## Requirements

| Requirement | Minimum Version |
| --- | --- |
| Platform | **Android only** (API 24 / Android 7.0 – API 36 / Android 16) |
| React Native | New Architecture with `react-native-nitro-modules` (`^0.37.2`) |
| Rust toolchain | **Not required** (only needed when developing this library from source) |

---

## Installation

```bash
yarn add @vioku/react-native-escpos react-native-nitro-modules
# or
npm install @vioku/react-native-escpos react-native-nitro-modules
```

Android autolinking and Bluetooth manifest permissions (API 24–36, including `neverForLocation` on Android 12+) are configured automatically. See [Getting Started](./docs/getting-started.md) for permission flow details.

---

## Minimal Usage

```ts
import {
  Bluetooth,
  Escpos,
  createBluetoothPrinter,
} from '@vioku/react-native-escpos';

// 1. Request Android Bluetooth permissions (API 24–36 handled automatically)
const granted = await Bluetooth.requestPermissions();
if (!granted) throw new Error('Bluetooth permission denied');

// 2. Connect to a paired thermal printer
const printer = await createBluetoothPrinter('66:22:33:44:55:66', {
  timeoutMs: 8000,
});

// 3. Build & print a receipt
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

await printer.print(receipt, { chunkSize: 512, delayMs: 10 });
await printer.disconnect();
```

---

## Documentation

| Guide | Description |
| --- | --- |
| [**Documentation Hub**](./docs/README.md) | Overview and full table of contents |
| [**Getting Started**](./docs/getting-started.md) | Installation, Android API 24–36 permissions, and first print |
| [**Receipt Builder**](./docs/receipt-builder.md) | `.group()`, `.each()`, `.if()`, tables, QR, barcodes, and `.build()` vs `.buildSync()` |
| [**Multilingual & Images**](./docs/multilingual-and-images.md) | Encodings, `mode: 'raster'` (JP/CN/KR/HI/TH/AR), `prepareImage()`, dithering, and banding |
| [**Bluetooth & Transports**](./docs/bluetooth-and-transport.md) | Discovery, connect options, chunked writes, events, two-way `read()`, and custom transports |
| [**TSC Labels**](./docs/tsc-labels.md) | Printing thermal sticker labels with `Tsc.label()` |
| [**React Hooks**](./docs/react-hooks.md) | `useBluetoothState`, `useBluetoothScan`, and `usePrinter` |
| [**API Reference**](./docs/api-reference.md) | Complete TypeScript API, options, allowed values, and `EscposErrorCode` reference |
| [**Troubleshooting & FAQ**](./docs/troubleshooting.md) | Common thermal printer issues (chunking, CJK/Arabic/Hindi, pairing, QR fallback) |

---

## Limitations

- **Android only (for now)** — iOS support is planned for a future release (`ios: null` in `react-native.config.js` until implemented). Calling native APIs on non-Android platforms throws `EscposError('UNSUPPORTED_PLATFORM')`.
- **Built-in transport is Bluetooth Classic (SPP / RFCOMM)** — BLE, Wi-Fi/TCP (port 9100), and USB OTG are not built in yet, but can be integrated cleanly via the [`PrinterTransport`](./docs/bluetooth-and-transport.md#custom-printertransport) interface.
- **Native text encoding depends on printer firmware ROM** — budget thermal printers typically only include ASCII/Latin ROMs (`cp437`/`cp1252`). Use `mode: 'raster'` or `Escpos.rasterText()` for Japanese, Chinese, Korean, Hindi, Thai, Arabic (RTL), or Emoji on any printer.
- **`Bluetooth.disable()` is not provided** — Android 13 (API 33+) removed silent Bluetooth toggling for apps.

---

## Contributing & License

See [CONTRIBUTING.md](./CONTRIBUTING.md) for local Rust + Android development instructions.

Licensed under the [MIT License](./LICENSE).
