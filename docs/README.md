# Documentation — `@vioku/react-native-escpos`

[← Back to README](../README.md)

Complete documentation for `@vioku/react-native-escpos`, organized from initial setup through printing guides, API reference, and troubleshooting.

---

## Getting Started

- **[Getting Started](./getting-started.md)** — Requirements, installation (`npm`, `Yarn`, `Bun`), React Native CLI & Expo Development Build setup, Android API 24–36 & iOS `Info.plist` permissions, and your first receipt.

## Core Concepts

- **[Bluetooth & Transports](./bluetooth-and-transport.md)** — BLE (GATT) and Wi-Fi / LAN (TCP/IP) on Android & iOS, plus Android Bluetooth Classic (SPP) and USB / OTG connection lifecycle, LAN mDNS + multi-port discovery, one-shot `Tcp.send()`, USB hot-plug, MTU/chunked writes, events, two-way `read()`, and custom `PrinterTransport` adapters.
- **[React Hooks](./react-hooks.md)** — Using `@vioku/react-native-escpos/react` (`useBleState`, `useBleScan`, `useBlePrinter`, `useTcpScan`, `useTcpPrinter`, `useBluetoothState`, `useBluetoothScan`, `usePrinter`, `useUsbDevices`, `useUsbPrinter`) with automatic listener cleanup.

## Printing Guides

- **[Receipt Builder](./receipt-builder.md)** — Paper sizing, text formatting, `.group()`, `.each()`, `.if()`, rows, tables, QR codes, 1D barcodes, `.build()` vs `.buildSync()`, and the stateless low-level API.
- **[Multilingual Text & Images](./multilingual-and-images.md)** — Native printer code pages, universal `mode: 'raster'` text (Japanese, Chinese, Korean, Hindi, Thai, Arabic RTL, Emoji), caching with `Escpos.prepareText()` / `Escpos.prepareImage()`, dithering modes, and vertical raster banding.
- **[TSC Label Printing](./tsc-labels.md)** — Declarative TSPL thermal label printing with `Tsc.label()`.

## API Reference

- **[API Reference](./api-reference.md)** — All top-level and `/react` exports, method signatures, option tables with allowed values and defaults, TypeScript interfaces (`Printer`, `PrinterTransport`, `PrinterDevice`, `RasterImage`), and `EscposErrorCode`.

## Resources

- **[Troubleshooting & FAQ](./troubleshooting.md)** — Resolving Gradle autolinking errors, corrupted raster output, non-Latin scripts, budget printer pairing, Android 10–11 discovery, and QR fallbacks.
- **[Example App](../example/src/App.tsx)** — Runnable React Native example screen demonstrating scanning, connecting, and printing receipts.
- **[Changelog / Releases](https://github.com/vioku/react-native-escpos/releases)** — Release notes for each published version.
- **[Contributing Guide](../CONTRIBUTING.md)** — Building the Rust core and running tests locally.

---

## Architecture Overview

```text
Your React Native App (TypeScript)
 ├── @vioku/react-native-escpos/react  (Optional React Hooks)
 ├── Escpos / ReceiptBuilder / Tsc     (Typed JS API & Fluent Builder)
 │    ├── EscposEncoder (Shared C++) ──► Rust libescpos_ffi.so (Android) / EscposFfi.xcframework (iOS)
 │    ├── TscEncoder    (Shared C++) ──► Rust libescpos_ffi.so (Android) / EscposFfi.xcframework (iOS)
 │    └── TextRenderer  (Kotlin/Swift)─► Android StaticLayout / iOS CoreText (Unicode/RTL/Color Emoji)
 └── Printer / PrinterTransport
      ├── BleManager       (Kotlin/Swift)─► Android & iOS BLE GATT (CoreBluetooth + Android BLE)
      ├── TcpManager       (Kotlin/Swift)─► Android & iOS Wi-Fi / LAN TCP/IP (Multi-Printer + mDNS/Subnet Scan)
      ├── BluetoothManager (Kotlin) ──► Android Bluetooth Classic SPP (API 24–36)
      └── UsbManager       (Kotlin) ──► Android USB Host / OTG (Multi-Printer + Bulk Transfer)
```

- **Encoding is decoupled from I/O:** `Escpos` and `Tsc` only produce `Uint8Array` byte payloads on both Android and iOS. They never touch sockets directly.
- **Transport layer:** `Printer` wraps any `PrinterTransport` (`Bluetooth.transport(...)`, `Ble.transport(...)`, `Tcp.transport(...)`, `Usb.transport(...)`, or a custom mock/adapter).
- **Structured errors:** Every native Rust, C++, Kotlin, and Swift failure is normalized into an `EscposError` with a stable `EscposErrorCode`.
