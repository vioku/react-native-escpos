# `@vioku/react-native-escpos` Example App

Android example app for testing `@vioku/react-native-escpos` on real devices and Bluetooth thermal printers.

## Features Demonstrated

- **Classic (SPP), BLE (GATT), Wi-Fi / TCP (9100), & USB / OTG** mode switcher (`useBluetoothState`, `useBluetoothScan`, `usePrinter`, `useBleScan`, `useBlePrinter`, `useTcpScan`, `useTcpPrinter`, `useUsbDevices`, `useUsbPrinter`)
- LAN multi-port printer scanner (`9100` or `9100,9101,9102`), direct IP `Ping`, one-shot `Tcp.send()` printing, and USB OTG hot-plug listing with permission status
- Runtime Android Bluetooth permission flow (API 24–36)
- Demo POS receipt with `.group()`, `.each()`, `.if()`, and raster QR code
- Multilingual print test (CP437, CP1252, and universal `mode: 'raster'` for Japanese, Chinese, Korean, Hindi, Thai, and Arabic RTL)

## Running on Android

From the repository root:

```sh
# 1. Install workspace dependencies
yarn

# 2. Generate Nitro bindings (first time or after editing *.nitro.ts)
yarn nitrogen

# 3. Start Metro
yarn example start

# 4. Build and install on a connected Android device
yarn example android
```

> Note: Physical Bluetooth Classic (SPP) and BLE testing requires a real Android device and thermal printer (emulators do not expose Bluetooth hardware).
