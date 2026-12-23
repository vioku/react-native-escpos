# Documentation — `@vioku/react-native-escpos`

[← Back to README](../README.md)

Welcome to the `@vioku/react-native-escpos` documentation. Everything is split into focused guides so you can find what you need quickly.

## Guides

1. **[Getting Started](./getting-started.md)** — Requirements, installation, Android API 24–36 permission handling, and your first receipt.
2. **[Receipt Builder](./receipt-builder.md)** — Fluent receipt composition with `.group()`, `.each()`, `.if()`, scoped styles, tables, QR codes, barcodes, and `.build()` vs `.buildSync()`.
3. **[Multilingual Text & Images](./multilingual-and-images.md)** — Native printer code pages, universal `mode: 'raster'` text (Japanese, Chinese, Korean, Hindi, Thai, Arabic RTL, Emoji), logo caching with `Escpos.prepareImage()`, dithering, and vertical raster banding.
4. **[Bluetooth & Transports](./bluetooth-and-transport.md)** — Scanning, pairing/unpairing, reliable SPP connections, chunked flow control, events, two-way printer status (`read()` / `Escpos.status()`), and building custom `PrinterTransport` adapters (TCP/USB/Mock).
5. **[TSC Label Printing](./tsc-labels.md)** — Printing thermal sticker/shipping labels using `Tsc.label()`.
6. **[React Hooks](./react-hooks.md)** — Using `@vioku/react-native-escpos/react` (`useBluetoothState`, `useBluetoothScan`, `usePrinter`).
7. **[API Reference](./api-reference.md)** — Complete method signatures, option interfaces, allowed values, and `EscposErrorCode` list.
8. **[Troubleshooting & FAQ](./troubleshooting.md)** — Fixing corrupted images, non-Latin scripts, budget printer pairing, and Android 10–11 discovery.

## Architecture Overview

```text
Your React Native App (TypeScript)
 ├── @vioku/react-native-escpos/react  (Optional React Hooks)
 ├── Escpos / ReceiptBuilder / Tsc     (Typed JS API & Fluent Builder)
 │    ├── EscposEncoder (C++ Nitro) ──► Rust libescpos_ffi.so (Prebuilt 4 ABIs)
 │    ├── TscEncoder    (C++ Nitro) ──► Rust libescpos_ffi.so
 │    └── TextRenderer  (Kotlin)    ──► Android StaticLayout (Unicode/RTL/Emoji)
 └── Printer / PrinterTransport
      └── BluetoothManager (Kotlin) ──► Android Bluetooth SPP (API 24–36)
```
