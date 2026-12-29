# API Reference

[← React Hooks](./react-hooks.md) · [Docs Hub](./README.md) · [Next: Troubleshooting →](./troubleshooting.md)

---

## Top-Level Exports (`@vioku/react-native-escpos`)

- `Escpos` — Stateless ESC/POS command builders, image helpers, and `Escpos.receipt()`
- `ReceiptBuilder` — Fluent receipt builder class
- `RasterImage` — Pre-decoded, reusable 1-bit monochrome bitmap
- `Bluetooth` — Android Bluetooth Classic (SPP) manager
- `Ble` — Android Bluetooth Low Energy (GATT) manager
- `Tcp` — Android Wi-Fi / LAN (TCP/IP port 9100) multi-printer manager & LAN scanner
- `Usb` — Android USB Host / OTG multi-printer manager & hot-plug monitor
- `Tsc` — TSPL / TSC label encoder
- `createPrinter(transport, defaultWriteOptions?)` — Transport-agnostic `Printer` facade
- `createBluetoothPrinter(address, options?)` — Bluetooth SPP `Printer` shorthand
- `createBlePrinter(address, options?)` — BLE GATT `Printer` shorthand
- `createTcpPrinter(host, options?)` — Wi-Fi / LAN TCP `Printer` shorthand
- `createUsbPrinter(deviceId, options?)` — USB Host / OTG `Printer` shorthand
- `EscposError`, `toEscposError` — Structured error class & native error parser
- `resolvePaper(paper?)`, `concatBytes(chunks)` — Utility helpers

## Subpath Exports (`@vioku/react-native-escpos/react`)

- `useBluetoothState()`
- `useBluetoothScan()`
- `usePrinter()`
- `useBleScan()`
- `useBlePrinter()`
- `useTcpScan()`
- `useTcpPrinter()`
- `useUsbDevices(options?)`
- `useUsbPrinter()`

---

## `Escpos`

| Method | Signature | Sync/Async |
| --- | --- | --- |
| `version` | `() => string` | Sync |
| `init` | `() => Uint8Array` | Sync |
| `text` | `(content: string, options?: TextOptions) => Uint8Array` | Sync |
| `hr` | `(char?: string, options?: { paper?: PaperConfig }) => Uint8Array` | Sync |
| `row` | `(left: string, right: string, options?: RowOptions) => Uint8Array` | Sync |
| `table` | `(spec: TableSpec) => Uint8Array` | Sync |
| `qr` | `(data: string, options?: QrOptions) => Uint8Array` | Sync |
| `barcode` | `(data: string, options?: BarcodeOptions) => Uint8Array` | Sync |
| `cut` | `(options?: CutOptions) => Uint8Array` | Sync |
| `drawer` | `(options?: DrawerOptions) => Uint8Array` | Sync |
| `feed` | `(lines?: number) => Uint8Array` | Sync |
| `feedDots` | `(dots: number) => Uint8Array` | Sync |
| `beep` | `(count?: number, durationUnits?: number) => Uint8Array` | Sync |
| `selfTest` | `() => Uint8Array` | Sync |
| `status` | `(request?: StatusRequest) => Uint8Array` | Sync |
| `raw` | `(bytes: Uint8Array) => Uint8Array` | Sync |
| `concat` | `(chunks: ReadonlyArray<Uint8Array \| null \| undefined \| false>) => Uint8Array` | Sync |
| `encodeRaster` | `(raster: RasterImage, options?: ImageOptions) => Uint8Array` | Sync |
| `prepareImage` | `(source: Uint8Array \| string, options?: ImageOptions) => Promise<RasterImage>` | Async |
| `image` | `(source: Uint8Array \| string \| RasterImage, options?: ImageOptions) => Promise<Uint8Array>` | Async |
| `prepareText` | `(content: string, options?: RasterTextOptions) => Promise<RasterImage>` | Async |
| `rasterText` | `(content: string, options?: RasterTextOptions) => Promise<Uint8Array>` | Async |
| `receipt` | `(options?: ReceiptOptions) => ReceiptBuilder` | Sync |

---

## `ReceiptBuilder`

All builder methods return `this` for chaining (and can also be called imperatively inside standard `if`/`for` blocks).

### Builder Methods

| Method | Signature | Notes |
| --- | --- | --- |
| `group` | `(fn: (r: ReceiptBuilder) => void) => this` | Groups commands or applies a reusable sub-template |
| `group` *(scoped)* | `(style: ReceiptStyleDefaults, fn: (r: ReceiptBuilder) => void) => this` | Applies scoped style defaults for the duration of `fn`, then resets |
| `each` | `<T>(items: readonly T[], fn: (r: ReceiptBuilder, item: T, index: number) => void) => this` | Loops over `items` (`index` is 0-based; no-op if `items` is empty) |
| `if` | `<T>(condition: T \| null \| undefined \| false, thenFn: (r: ReceiptBuilder, value: NonNullable<T>) => void, elseFn?: (r: ReceiptBuilder) => void) => this` | Runs `thenFn` with narrowed `value` when truthy, or `elseFn` when falsy |
| `text` | `(content: string, options?: ReceiptTextOptions) => this` | Native text (default) or universal raster (`mode: 'raster'`) |
| `hr` | `(char?: string) => this` | Horizontal divider filling `paper.charsPerLine` (default `'-'`) |
| `row` | `(left: string, right: string, options?: RowOptions) => this` | Two-column left/right-aligned row with auto-wrap |
| `table` | `(spec: TableSpec) => this` | Multi-column table with auto-width & cell wrapping |
| `qr` | `(data: string, options?: QrOptions) => this` | QR code (`mode: 'native'` or `'raster'`) |
| `barcode` | `(data: string, options?: BarcodeOptions) => this` | 1D barcode (`code128`, `ean13`, `code39`, etc.) |
| `image` | `(source: Uint8Array \| string \| RasterImage, options?: ImageOptions) => this` | Lazy image encode; `RasterImage` stays sync for `buildSync()` |
| `feed` | `(lines?: number) => this` | Feed `lines` lines (`0–255`, default `1`) |
| `feedDots` | `(dots: number) => this` | Feed `dots` vertical motion units (`0–255`) |
| `cut` | `(options?: CutOptions) => this` | Feed & paper cut (default: partial cut + 3 feed lines) |
| `drawer` | `(options?: DrawerOptions) => this` | Kick cash drawer pulse (`ESC p`) |
| `beep` | `(count?: number, durationUnits?: number) => this` | Sound buzzer (`1–9` each; default `1`, `2`) |
| `raw` | `(bytes: Uint8Array) => this` | Escape hatch to append raw printer bytes |

### Terminal Methods

| Method | Signature | Notes |
| --- | --- | --- |
| `build` | `() => Promise<Uint8Array>` | Compiles all queued commands (runs raw images & `mode: 'raster'` text sequentially to keep peak memory low) |
| `buildSync` | `() => Uint8Array` | Synchronous build; throws `EscposError('ASYNC_REQUIRED')` if any raw image or `mode: 'raster'` text is queued |

### Control Flow & `.group()` Scoping Rules

- **Consistent callbacks:** `.group()`, `.each()`, and `.if()` always pass `r` (`ReceiptBuilder`) as the first argument and expect `void` (no `return r` needed).
- **Nesting & automatic reset:** Nested `.group()` calls merge with their parent's `ReceiptStyleDefaults` and automatically restore the previous style on exit (even if an exception is thrown).
- **Per-call overrides:** Explicit options passed to a command (e.g. `r.text('Sub', { bold: false })`) always override the active `.group()` style.
- **Style inheritance by method:**

| Method inside `.group(style, fn)` | Inherited `ReceiptStyleDefaults` fields |
| --- | --- |
| `.text()` | All fields (`align`, `bold`, `underline`, `invert`, `rotate`, `font`, `size`, `encoding`, `codePageNumber`, `mode`, `fontSize`, `lineSpacing`) |
| `.row()` | `bold`, `underline`, `invert`, `font`, `encoding`, `codePageNumber` |
| `.table()` | `encoding`, `codePageNumber` |
| `.qr()`, `.barcode()`, `.image()` | `align` (defaults to `'center'` if unset) |

```ts
const receipt = await Escpos.receipt({ paper: 58 })
  .group({ align: 'center', bold: true }, (r) => {
    r.text('TOKO MAJU', { size: [2, 2] });
    r.text('Jl. Sudirman No. 10', { bold: false }); // overrides bold only
    r.group({ mode: 'raster', fontSize: 24 }, (r2) => {
      // Inherits align='center' + bold=true from parent, adds mode='raster'
      r2.text('ありがとうございます');
    });
  })
  // Back to default align='left', bold=false, mode='native'
  .each(items, (r, item, i) => {
    r.row(`${i + 1}. ${item.name}`, item.price);
  })
  .if(
    order.note,
    (r, note) => r.text(`Note: ${note}`), // `note` is narrowed to `string`
    (r) => r.text('Thank you!')
  )
  .cut()
  .build();
```

---

## `Bluetooth`

| Method | Signature |
| --- | --- |
| `isSupported` | `() => boolean` |
| `isEnabled` | `() => Promise<boolean>` |
| `requestEnable` | `() => Promise<boolean>` |
| `hasPermissions` | `() => boolean` |
| `requestPermissions` | `() => Promise<boolean>` |
| `getPairedDevices` | `() => Promise<PrinterDevice[]>` |
| `startDiscovery` | `() => Promise<void>` |
| `stopDiscovery` | `() => Promise<void>` |
| `connect` | `(address: string, options?: ConnectOptions) => Promise<PrinterDevice>` |
| `disconnect` | `() => Promise<void>` |
| `unpair` | `(address: string) => Promise<void>` |
| `getConnectedDevice` | `() => Promise<PrinterDevice \| null>` |
| `write` | `(data: Uint8Array, options?: WriteOptions) => Promise<number>` |
| `read` | `(timeoutMs?: number) => Promise<Uint8Array>` |
| `transport` | `(address: string, options?: ConnectOptions) => Promise<PrinterTransport>` |
| `on` | `<E extends keyof BluetoothEventMap>(event: E, listener) => () => void` *(throws `INVALID_ARGUMENT` on unknown event)* |

### `PrinterDevice`

| Property | Type | Description |
| --- | --- | --- |
| `name` | `string` | Advertised Bluetooth device name (may be empty) |
| `address` | `string` | Bluetooth MAC address (`XX:XX:XX:XX:XX:XX`) |
| `bonded` | `boolean` | Whether the device is paired in Android settings |
| `connected` | `boolean` | Whether this device is currently connected via SPP |

### `BluetoothEventMap`

- `deviceFound`: `PrinterDevice`
- `discoveryFinished`: `void`
- `connected`: `PrinterDevice`
- `disconnected`: `{ address: string }`
- `connectionFailed`: `{ address: string; reason: string }`
- `bluetoothStateChanged`: `{ enabled: boolean }`

---

## `Ble`

| Method | Signature |
| --- | --- |
| `isSupported` | `() => boolean` |
| `isEnabled` | `() => Promise<boolean>` |
| `requestEnable` | `() => Promise<boolean>` *(Android opens system enable prompt; iOS returns current adapter state)* |
| `hasPermissions` | `() => boolean` |
| `requestPermissions` | `() => Promise<boolean>` |
| `startScan` | `(options?: BleScanOptions) => Promise<void>` |
| `stopScan` | `() => Promise<void>` |
| `connect` | `(address: string, options?: BleConnectOptions) => Promise<BleDevice>` |
| `disconnect` | `() => Promise<void>` |
| `getConnectedDevice` | `() => Promise<BleDevice \| null>` |
| `getNegotiatedMtu` | `() => number` *(returns `23` when disconnected)* |
| `write` | `(data: Uint8Array, options?: WriteOptions) => Promise<number>` |
| `read` | `(timeoutMs?: number) => Promise<Uint8Array>` |
| `transport` | `(address: string, options?: BleConnectOptions) => Promise<PrinterTransport>` |
| `on` | `<E extends keyof BleEventMap>(event: E, listener) => () => void` *(throws `INVALID_ARGUMENT` on unknown event)* |

### `BleDevice`

| Property | Type | Description |
| --- | --- | --- |
| `name` | `string` | Advertised BLE device name (may be empty) |
| `address` | `string` | Bluetooth MAC address on Android (`XX:XX:XX:XX:XX:XX`) or CoreBluetooth peripheral UUID on iOS |
| `rssi` | `number` | Signal strength in dBm during scan (`0` when unavailable or queried outside scan) |
| `connected` | `boolean` | Whether this device is currently connected via BLE GATT |

### `BleEventMap`

- `deviceFound`: `BleDevice`
- `scanFinished`: `void`
- `scanFailed`: `{ code: number; reason: string }`
- `connected`: `BleDevice`
- `disconnected`: `{ address: string }`
- `connectionFailed`: `{ address: string; reason: string }`
- `bluetoothStateChanged`: `{ enabled: boolean }` *(native Android & iOS BLE adapter state)*

---

## `Tcp`

| Method | Signature |
| --- | --- |
| `isSupported` | `() => boolean` |
| `connect` | `(host: string, options?: TcpConnectOptions) => Promise<TcpDevice>` |
| `disconnect` | `(connectionId?: string) => Promise<void>` *(omitting `connectionId` closes all active TCP connections)* |
| `getConnectedDevices` | `() => Promise<TcpDevice[]>` |
| `ping` | `(host: string, options?: TcpConnectOptions) => Promise<boolean>` *(returns `false` on network `IOException`)* |
| `write` | `(connectionId: string, data: Uint8Array, options?: WriteOptions) => Promise<number>` |
| `send` | `(host: string, data: Uint8Array \| ReceiptBuilder, options?: TcpSendOptions) => Promise<number>` *(native one-shot socket outside the connection pool; returns total bytes written)* |
| `read` | `(connectionId: string, timeoutMs?: number) => Promise<Uint8Array>` |
| `startScan` | `(options?: TcpScanOptions) => Promise<void>` |
| `stopScan` | `() => Promise<void>` |
| `transport` | `(host: string, options?: TcpConnectOptions) => Promise<PrinterTransport>` *(lifecycle-guarded against stale reconnects)* |
| `on` | `<E extends keyof TcpEventMap>(event: E, listener) => () => void` *(throws `INVALID_ARGUMENT` on unknown event)* |

### `TcpDevice`

| Property | Type | Description |
| --- | --- | --- |
| `id` | `string` | Canonical connection key (`${host}:${port}`, lowercase, bracketed IPv6) |
| `host` | `string` | IP address or hostname |
| `port` | `number` | TCP port (`1–65535`) |
| `name` | `string` | Friendly service name from mDNS (empty for direct / subnet hits) |
| `source` | `TcpDeviceSource` (`'direct' \| 'mdns' \| 'subnet'`) | How the device entry was obtained |
| `connected` | `boolean` | Whether this connection is currently active |

### `TcpEventMap`

- `deviceFound`: `TcpDevice`
- `scanFinished`: `void`
- `scanFailed`: `{ code: number; reason: string }`
- `connected`: `TcpDevice`
- `disconnected`: `{ id: string; host: string; port: number }`
- `connectionFailed`: `{ id: string; host: string; port: number; reason: string }`

---

## `Usb`

| Method | Signature |
| --- | --- |
| `isSupported` | `() => boolean` |
| `getDevices` | `(options?: UsbListOptions) => Promise<UsbDevice[]>` |
| `hasPermission` | `(deviceId: string) => boolean` |
| `requestPermission` | `(deviceId: string, timeoutMs?: number) => Promise<boolean>` |
| `connect` | `(deviceId: string, options?: UsbConnectOptions) => Promise<UsbDevice>` |
| `disconnect` | `(deviceId?: string) => Promise<void>` *(omitting `deviceId` closes all active USB connections)* |
| `getConnectedDevices` | `() => Promise<UsbDevice[]>` |
| `write` | `(deviceId: string, data: Uint8Array, options?: WriteOptions) => Promise<number>` |
| `read` | `(deviceId: string, timeoutMs?: number) => Promise<Uint8Array>` |
| `transport` | `(deviceId: string, options?: UsbConnectOptions) => Promise<PrinterTransport>` *(lifecycle-guarded against stale unplug/reconnect)* |
| `on` | `<E extends keyof UsbEventMap>(event: E, listener) => () => void` *(throws `INVALID_ARGUMENT` on unknown event)* |

### `UsbDevice`

| Property | Type | Description |
| --- | --- | --- |
| `id` | `string` | Unique Android USB bus path (`device.deviceName`, e.g. `"/dev/bus/usb/001/002"`) |
| `deviceId` | `number` | Ephemeral OS integer device ID for the current plug session |
| `vendorId` | `number` | USB Vendor ID (VID) |
| `productId` | `number` | USB Product ID (PID) |
| `productName` | `string` | USB product name string (may be empty) |
| `manufacturerName` | `string` | USB manufacturer name string (may be empty) |
| `serialNumber` | `string` | USB serial number (populated only after permission is granted on Android 10+) |
| `isPrinterClass` | `boolean` | `true` if device or any interface advertises USB Printer Class (`0x07`) |
| `hasPermission` | `boolean` | Whether Android USB permission is currently granted |
| `connected` | `boolean` | Whether this device is currently open and claimed |

### `UsbEventMap`

- `deviceAttached`: `UsbDevice`
- `deviceDetached`: `{ id: string; vendorId: number; productId: number }`
- `connected`: `UsbDevice`
- `disconnected`: `{ id: string }`
- `connectionFailed`: `{ id: string; reason: string }`

---

## `Printer`, `PrinterTransport` & Helpers

### `Printer`

Returned by `createPrinter()`, `createBluetoothPrinter()`, `createBlePrinter()`, `createTcpPrinter()`, and `createUsbPrinter()`:

| Method | Signature | Description |
| --- | --- | --- |
| `print` | `(data: Uint8Array \| ReceiptBuilder, options?: WriteOptions) => Promise<number>` | Builds a `ReceiptBuilder` if passed, writes bytes to the transport, and returns bytes written |
| `read` *(optional)* | `(timeoutMs?: number) => Promise<Uint8Array>` | Present when the underlying `PrinterTransport` implements `read()` |
| `disconnect` | `() => Promise<void>` | Closes the underlying transport |

### `PrinterTransport`

| Method | Signature | Required |
| --- | --- | --- |
| `write` | `(data: Uint8Array, options?: WriteOptions) => Promise<number>` | Yes |
| `disconnect` | `() => Promise<void>` | Yes |
| `read` | `(timeoutMs?: number) => Promise<Uint8Array>` | No |

### `BluetoothPrinterOptions`, `BlePrinterOptions`, `TcpPrinterOptions` & `UsbPrinterOptions`

- `BluetoothPrinterOptions` extends `ConnectOptions` with `write?: WriteOptions`.
- `BlePrinterOptions` extends `BleConnectOptions` with `write?: WriteOptions`.
- `TcpPrinterOptions` extends `TcpConnectOptions` with `write?: WriteOptions`.
- `TcpSendOptions` extends `TcpConnectOptions` with `write?: WriteOptions`.
- `UsbPrinterOptions` extends `UsbConnectOptions` with `write?: WriteOptions`.

### `RasterImage`

Pre-decoded, 1-bit monochrome bitmap returned by `Escpos.prepareImage()` and `Escpos.prepareText()`:

| Property | Type | Description |
| --- | --- | --- |
| `widthDots` | `number` | Image width in thermal printer dots |
| `heightDots` | `number` | Image height in thermal printer dots |
| `widthBytes` | `number` | Packed row stride in bytes (`Math.ceil(widthDots / 8)`) |
| `data` | `Uint8Array` | Packed 1-bit monochrome raster buffer |

### Utility Helpers

| Function | Signature | Description |
| --- | --- | --- |
| `resolvePaper` | `(paper?: PaperConfig) => ResolvedPaper` | Resolves `58`, `80`, or custom config to `{ dotsPerLine, charsPerLine }` |
| `concatBytes` | `(chunks: ReadonlyArray<Uint8Array \| null \| undefined \| false>) => Uint8Array` | Concatenates byte chunks while skipping falsy entries |
| `toEscposError` | `(err: unknown, fallbackCode?: EscposErrorCode) => EscposError` | Normalizes native Rust/C++/Kotlin or JS errors into `EscposError` |

---

## React Hooks (`@vioku/react-native-escpos/react`)

| Hook | Return Properties & Methods |
| --- | --- |
| `useBleState()` | `{ supported: boolean; enabled: boolean; loading: boolean; refresh(): Promise<void>; requestEnable(): Promise<boolean>; requestPermissions(): Promise<boolean> }` (`BluetoothStateResult`, cross-platform Android & iOS) |
| `useBleScan()` | `{ devices: BleDevice[]; scanning: boolean; error: EscposError \| null; startScan(options?): Promise<void>; stopScan(): Promise<void> }` (`BleScanResult`) |
| `useBlePrinter()` | `{ device: BleDevice \| null; connected: boolean; connecting: boolean; printing: boolean; error: EscposError \| null; connect(address, options?): Promise<void>; disconnect(): Promise<void>; print(data, options?): Promise<number> }` (`BlePrinterHookResult`) |
| `useBluetoothState()` | `{ supported: boolean; enabled: boolean; loading: boolean; refresh(): Promise<void>; requestEnable(): Promise<boolean>; requestPermissions(): Promise<boolean> }` (`BluetoothStateResult`, Android SPP) |
| `useBluetoothScan()` | `{ devices: PrinterDevice[]; pairedDevices: PrinterDevice[]; scanning: boolean; error: EscposError \| null; startScan(): Promise<void>; stopScan(): Promise<void>; refreshPaired(): Promise<void> }` (`BluetoothScanResult`) |
| `usePrinter()` | `{ device: PrinterDevice \| null; connected: boolean; connecting: boolean; printing: boolean; error: EscposError \| null; connect(address, options?): Promise<void>; disconnect(): Promise<void>; print(data, options?): Promise<number> }` (`PrinterHookResult`) |
| `useTcpScan()` | `{ devices: TcpDevice[]; scanning: boolean; error: EscposError \| null; startScan(options?): Promise<void>; stopScan(): Promise<void> }` (`TcpScanResult`) |
| `useTcpPrinter()` | `{ device: TcpDevice \| null; connected: boolean; connecting: boolean; printing: boolean; error: EscposError \| null; connect(host, options?): Promise<void>; disconnect(): Promise<void>; print(data, options?): Promise<number>; send(host, data, options?): Promise<number>; ping(host, options?): Promise<boolean> }` (`TcpPrinterHookResult`) |
| `useUsbDevices(options?)` | `{ supported: boolean; devices: UsbDevice[]; loading: boolean; error: EscposError \| null; refresh(): Promise<void> }` (`UsbDevicesResult`) |
| `useUsbPrinter()` | `{ device: UsbDevice \| null; connected: boolean; connecting: boolean; printing: boolean; error: EscposError \| null; connect(deviceId, options?): Promise<void>; disconnect(): Promise<void>; print(data, options?): Promise<number> }` (`UsbPrinterHookResult`) |

---

## `Tsc`

- `Tsc.label(spec: LabelSpec): Promise<Uint8Array>`

### `LabelSpec`, `LabelPaper`, `LabelElement`, `TscRotation` & `TscBitmapMode`

- `TscRotation`: `0 | 90 | 180 | 270`
- `TscBitmapMode`: `'overwrite' | 'or' | 'xor'`
- `LabelPaper`: `{ widthMm: number; heightMm: number; gapMm?: number; gapOffsetMm?: number }`
- `LabelElement`: discriminated union of `'text' | 'qr' | 'barcode' | 'image' | 'box' | 'bar' | 'erase' | 'reverse'` elements (see [TSC Label Printing](./tsc-labels.md) for all element properties)
- `LabelSpec`: `{ paper: LabelPaper; density?: number; speed?: number; direction?: 0 | 1; reference?: [number, number]; tear?: boolean; peel?: boolean; cutter?: boolean; sound?: [number, number]; copies?: number; encoding?: Encoding; elements: LabelElement[] }`

---

## Options & Allowed Values

### `PaperConfig`

| Value | Dots / Line | Chars / Line (Font A) |
| --- | --- | --- |
| `58` *(default)* | `384` | `32` |
| `80` | `576` | `48` |
| `{ widthMm?, dotsPerLine?, charsPerLine? }` | Custom (`> 0`) | Custom (`> 0`) |

### `TextOptions` & `ReceiptTextOptions`

| Option | Allowed Values | Default | Notes |
| --- | --- | --- | --- |
| `align` | `'left' \| 'center' \| 'right'` | `'left'` | Horizontal alignment |
| `bold` | `boolean` | `false` | Emphasized text (`ESC E`) |
| `underline` | `'none' \| 'single' \| 'double' \| boolean` | `'none'` | `true` = `'single'`, `false` = `'none'` |
| `invert` | `boolean` | `false` | White text on black background (`GS B`) |
| `rotate` | `boolean` | `false` | 90° clockwise rotation (`ESC V`) |
| `font` | `'A' \| 'B'` | `'A'` | Printer built-in font (`ESC M`) |
| `size` | `1–8` or `[1–8, 1–8]` (`[width, height]`) | `1` | Character magnification (`GS !`) |
| `encoding` | `'cp437' \| 'cp850' \| 'cp1252' \| 'gbk' \| 'shift_jis' \| 'utf8' \| 'auto'` | `'cp437'` | `'auto'` picks `cp437` → `cp1252` → `utf8`; `'gbk'` wraps `FS &` / `FS .` |
| `codePageNumber` | `0–255` | encoding default | Explicit `ESC t n` override |
| `wrap` | `boolean \| number` | `false` | `true` wraps to `paper.charsPerLine`; number sets explicit column width |
| `newline` | `boolean` | `true` | Append trailing `LF` (`0x0A`) |
| `paper` | `PaperConfig` | `58` | Used when `wrap: true` |
| `mode` *(ReceiptBuilder only)* | `'native' \| 'raster'` | `'native'` | `'raster'` renders via Android `StaticLayout` / iOS `CoreText` (any script/RTL/Color Emoji); native-only options (`size`, `rotate`, `font`, `encoding`, `codePageNumber`, `wrap`, `newline`, `underline: 'double'`) are rejected in explicit `mode: 'raster'` |
| `width` *(ReceiptBuilder, raster)* | `8–2048` (dots) | `paper.dotsPerLine` | Raster text width in dots |
| `fontSize` *(ReceiptBuilder, raster)* | `8–160` (px) | `24` | Font size in pixels |
| `lineSpacing` *(ReceiptBuilder, raster)* | `0.8–3.0` | `1.15` | Line spacing multiplier |

> [!NOTE]
> **Sync vs Async Execution:** `text()`, `row()`, `table()`, `qr()`, `barcode()`, and `encodeRaster()` run synchronously in Rust via JSI so `ReceiptBuilder.buildSync()` stays synchronous. Keep very large tables or repeated `qr(..., { mode: 'raster' })` calls reasonable on low-end devices, and prefer pre-caching heavy images/multilingual blocks with async `prepareImage()` / `prepareText()`. All numeric integer parameters reject fractional, `NaN`, or out-of-range values with `EscposError('INVALID_ARGUMENT')`.

### `ReceiptStyleDefaults` & `ReceiptOptions`

`ReceiptStyleDefaults` can be passed to `Escpos.receipt(options)` or `.group(style, fn)`:

| Option | Allowed Values | Default |
| --- | --- | --- |
| `align` | `'left' \| 'center' \| 'right'` | `'left'` |
| `bold` | `boolean` | `false` |
| `underline` | `'none' \| 'single' \| 'double' \| boolean` | `'none'` |
| `invert` | `boolean` | `false` |
| `rotate` | `boolean` | `false` |
| `font` | `'A' \| 'B'` | `'A'` |
| `size` | `1–8` or `[1–8, 1–8]` (`[width, height]`) | `1` |
| `encoding` | `'cp437' \| 'cp850' \| 'cp1252' \| 'gbk' \| 'shift_jis' \| 'utf8' \| 'auto'` | `'cp437'` |
| `codePageNumber` | `0–255` | encoding default |
| `mode` | `'native' \| 'raster'` | `'native'` |
| `width` | `8–2048` (dots, when `mode: 'raster'`) | `paper.dotsPerLine` |
| `fontSize` | `8–160` (px, when `mode: 'raster'`) | `24` |
| `lineSpacing` | `0.8–3.0` (when `mode: 'raster'`) | `1.15` |

`ReceiptOptions` extends `ReceiptStyleDefaults` with:

| Option | Allowed Values | Default |
| --- | --- | --- |
| `paper` | `PaperConfig` | `58` |
| `init` | `boolean` | `true` (prepends `ESC @`) |

### `RowOptions`

| Option | Allowed Values | Default |
| --- | --- | --- |
| `paper` | `PaperConfig` | `58` |
| `bold` | `boolean` | `false` |
| `underline` | `'none' \| 'single' \| 'double' \| boolean` | `'none'` |
| `invert` | `boolean` | `false` |
| `font` | `'A' \| 'B'` | `'A'` |
| `encoding` | `'cp437' \| 'cp850' \| 'cp1252' \| 'gbk' \| 'shift_jis' \| 'utf8' \| 'auto'` | `'cp437'` |
| `codePageNumber` | `0–255` | encoding default |
| `gap` | `0–255` | `1` (minimum spaces between left & right) |

### `TableSpec` & `TableColumn`

| Option | Allowed Values | Default |
| --- | --- | --- |
| `columns` | `{ width?: number; align?: 'left' \| 'center' \| 'right'; header?: string }[]` | *(required, non-empty)* |
| `rows` | `string[][]` | *(required)* |
| `paper` | `PaperConfig` | `58` |
| `separator` | `string \| false` | `'-'` (set `false` to hide header divider) |
| `columnGap` | `number >= 0` | `1` |
| `headerBold` | `boolean` | `true` |
| `encoding` | `Encoding` | `'cp437'` |
| `codePageNumber` | `0–255` | encoding default |

### `QrOptions`

| Option | Allowed Values | Default |
| --- | --- | --- |
| `size` | `1–16` (dots per module) | `6` |
| `level` | `'L' \| 'M' \| 'Q' \| 'H'` | `'M'` |
| `align` | `'left' \| 'center' \| 'right'` | `'center'` |
| `mode` | `'native' \| 'raster'` | `'native'` (`'raster'` renders bitmap in Rust for universal compatibility) |

### `BarcodeOptions`

| Option | Allowed Values | Default |
| --- | --- | --- |
| `format` | `'upc-a' \| 'upc-e' \| 'ean13' \| 'ean8' \| 'code39' \| 'itf' \| 'codabar' \| 'code93' \| 'code128'` | `'code128'` |
| `width` | `2–6` (bar module width) | `2` |
| `height` | `1–255` (dots) | `64` |
| `hriPosition` | `'none' \| 'above' \| 'below' \| 'both'` | `'below'` |
| `hriFont` | `'A' \| 'B'` | `'A'` |
| `align` | `'left' \| 'center' \| 'right'` | `'center'` |

### `ImageOptions` & `RasterTextOptions`

| Option | Allowed Values | Default |
| --- | --- | --- |
| `width` | `1–65535` (`ImageOptions`) / `8–2048` (`RasterTextOptions`) | `paper.dotsPerLine` |
| `paper` | `PaperConfig` | `58` |
| `align` | `'left' \| 'center' \| 'right'` | `'center'` (images) / `'left'` (`rasterText`) |
| `dither` *(ImageOptions)* | `'threshold' \| 'floyd-steinberg' \| 'atkinson'` | `'floyd-steinberg'` |
| `threshold` *(ImageOptions)* | `0–255` | `128` |
| `background` *(ImageOptions)* | `'white' \| 'black'` | `'white'` (PNG alpha composite) |
| `maxBandHeight` | `0–65535` (`0` disables banding) | `256` |
| `cut` | `boolean \| CutOptions` | `false` (`true` = partial cut + 3 feed lines) |
| `bold` *(RasterTextOptions)* | `boolean` | `false` |
| `underline` *(RasterTextOptions)* | `'none' \| 'single' \| boolean` | `'none'` (`true` / `'single'` enables underline) |
| `invert` *(RasterTextOptions)* | `boolean` | `false` |
| `fontSize` *(RasterTextOptions)* | `8–160` (px) | `24` |
| `lineSpacing` *(RasterTextOptions)* | `0.8–3.0` | `1.15` |

### `CutOptions`, `DrawerOptions` & `StatusRequest`

| Interface | Option | Allowed Values | Default |
| --- | --- | --- | --- |
| `CutOptions` | `mode` | `'full' \| 'partial'` | `'partial'` |
| `CutOptions` | `feedLines` | `0–255` | `3` |
| `DrawerOptions` | `pin` | `0` (Pin 2) \| `1` (Pin 5) | `0` |
| `DrawerOptions` | `onMs` | `0–510` (ms, 2ms steps) | `100` |
| `DrawerOptions` | `offMs` | `0–510` (ms, 2ms steps) | `200` |
| `StatusRequest` | *(arg)* | `'printer' \| 'offline' \| 'error' \| 'paperRoll'` | `'paperRoll'` |

### `ConnectOptions`, `BleScanOptions`, `BleConnectOptions` & `WriteOptions`

| Interface | Option | Allowed Values | Default |
| --- | --- | --- | --- |
| `ConnectOptions` | `timeoutMs` | `integer 0–600_000` (ms, `0` uses default) | `10_000` |
| `ConnectOptions` | `insecure` | `boolean` | `false` |
| `ConnectOptions` | `autoRetry` | `boolean` | `true` (fallback secure ↔ insecure on failure; stops immediately on timeout) |
| `BleScanOptions` | `timeoutMs` | `integer 0–300_000` (ms, `0` = until `stopScan()`) | `10_000` |
| `BleScanOptions` | `serviceUuids` | `string[]` (UUID strings) | `[]` (scan all nearby BLE devices) |
| `BleConnectOptions` | `timeoutMs` | `integer 0–120_000` (ms, `0` uses default) | `10_000` |
| `BleConnectOptions` | `serviceUuid` | `string` (UUID) | auto-discover |
| `BleConnectOptions` | `writeCharacteristicUuid` | `string` (UUID) | auto-discover |
| `BleConnectOptions` | `notifyCharacteristicUuid` | `string` (UUID) | auto-discover |
| `BleConnectOptions` | `mtu` | `integer: 0 or 23–517` (`0` = auto OS MTU) | `512` |
| `BleConnectOptions` | `autoRetry` | `boolean` | `true` (retries once on Android GATT 133 or transient iOS connect error) |
| `TcpConnectOptions` | `port` | `integer 1–65535` | `9100` |
| `TcpConnectOptions` | `timeoutMs` | `integer 0–600_000` (ms, `0` uses default) | `5_000` (covers DNS + TCP connect) |
| `TcpConnectOptions` | `keepAlive` | `boolean` | `true` |
| `TcpConnectOptions` | `noDelay` | `boolean` | `true` (`TCP_NODELAY`) |
| `TcpScanOptions` | `port` | `integer 1–65535` | `9100` (ignored when `ports` is non-empty) |
| `TcpScanOptions` | `ports` | `number[]` (each `1–65535`) | `[9100]` |
| `TcpScanOptions` | `timeoutMs` | `integer 0–300_000` (ms, `0` uses native default) | `max(5_000, ports.length * 3_500)` |
| `TcpScanOptions` | `probeTimeoutMs` | `integer 0–30_000` (ms, `0` uses default) | `300` |
| `TcpScanOptions` | `useMdns` | `boolean` | `true` (`_pdl-datastream._tcp.`) |
| `TcpScanOptions` | `useSubnetScan` | `boolean` | `true` (IPv4 `/24` LAN probe) |
| `TcpScanOptions` | `subnetPrefix` | `string` (e.g. `'192.168.1'`) | auto-detect active Wi-Fi/Ethernet `/24` |
| `UsbListOptions` | `onlyPrinters` | `boolean` | `true` (Printer Class `0x07` + non-excluded bulk OUT) |
| `UsbConnectOptions` | `autoRequestPermission` | `boolean` | `true` |
| `UsbConnectOptions` | `permissionTimeoutMs` | `integer 0–600_000` (ms, `0` uses default) | `30_000` |
| `UsbConnectOptions` | `timeoutMs` | `integer 0–600_000` (ms, `0` uses default) | `5_000` (per-chunk `bulkTransfer` timeout) |
| `UsbConnectOptions` | `interfaceIndex` | `integer >= -1` | `-1` (auto-discover Printer Class → bulk OUT) |
| `UsbConnectOptions` | `forceClaim` | `boolean` | `true` |
| `WriteOptions` | `chunkSize` | `integer 0–65_536` (BLE) / `0–16_777_216` (SPP, TCP, USB) | `512` (SPP) / `0` auto `mtu - 3` (BLE) / `4096` (TCP, `0` = full) / `4096` (USB, `0` = 16 KB cap) |
| `WriteOptions` | `delayMs` | `integer 0–60_000` (ms) | `0` |

### `LabelSpec` (TSC)

| Option | Allowed Values | Default |
| --- | --- | --- |
| `paper` | `{ widthMm: number; heightMm: number; gapMm?: number; gapOffsetMm?: number }` | `gapMm: 2`, `gapOffsetMm: 0` |
| `density` | `0–15` | printer default |
| `speed` | `number >= 1` (inches/sec) | printer default |
| `direction` | `0` (forward) \| `1` (backward) | printer default |
| `reference` | `[xDots, yDots]` | printer default |
| `tear` / `peel` / `cutter` | `boolean` | printer default |
| `sound` | `[level (0–9), intervalMs]` | none |
| `copies` | `number >= 1` | `1` |
| `encoding` | `Encoding` | `'cp437'` |
| `elements[].rotate` | `0 \| 90 \| 180 \| 270` | `0` |
| `elements[image].mode` | `'overwrite' \| 'or' \| 'xor'` | `'overwrite'` |

---

## `EscposError` & `EscposErrorCode`

Every native Rust, C++, Kotlin, and Swift failure is normalized into an `EscposError` with a stable `code`:

```ts
import { EscposError } from '@vioku/react-native-escpos';

try {
  await printer.print(receipt);
} catch (err) {
  if (err instanceof EscposError) {
    switch (err.code) {
      case 'PERMISSION_DENIED':
        // Prompt user to grant Bluetooth permission
        break;
      case 'BLUETOOTH_DISABLED':
        // Call Ble.requestEnable() (Android opens prompt; iOS returns current state)
        break;
      case 'CONNECTION_TIMEOUT':
      case 'DISCONNECTED':
        // Reconnect and retry
        break;
      default:
        console.error(`[${err.code}] ${err.message}`);
    }
  }
}
```

| Code | Meaning |
| --- | --- |
| `UNSUPPORTED_PLATFORM` | Called on an unsupported platform (e.g. Classic `Bluetooth` or `Usb` on iOS, or any native API on Web) |
| `BLUETOOTH_UNSUPPORTED` | Device has no Bluetooth adapter or lacks Bluetooth LE hardware support (including iOS Simulator for BLE) |
| `BLUETOOTH_DISABLED` | Bluetooth is turned off |
| `PERMISSION_DENIED` | Required Android Bluetooth/Location/USB permission or iOS Bluetooth (`NSBluetoothAlwaysUsageDescription`) / Local Network (`NSLocalNetworkUsageDescription`, `NSBonjourServices`) permission not granted |
| `DEVICE_NOT_FOUND` | Target Bluetooth/BLE peripheral or USB device not found (or detached) |
| `CONNECTION_TIMEOUT` | Transport connect (SPP socket, BLE GATT connect/discovery, or TCP DNS/connect) exceeded `timeoutMs` |
| `CONNECTION_FAILED` | Transport connection (SPP, BLE GATT, TCP socket, or USB interface claim) failed |
| `DISCONNECTED` | Printer is not connected, connection was lost, stale transport was closed, or manager shut down |
| `WRITE_FAILED` | Writing bytes to SPP socket, BLE GATT characteristic, TCP socket, or USB bulk endpoint failed or timed out |
| `INVALID_IMAGE` | Corrupt, empty, or unsupported image data |
| `UNSUPPORTED_ENCODING` | Unknown character encoding name/code |
| `INVALID_ARGUMENT` | Parameter out of valid range |
| `ENCODING_FAILED` | QR/barcode payload could not be encoded |
| `ASYNC_REQUIRED` | `.buildSync()` called with queued raw image or `mode: 'raster'` text |
| `INTERNAL_ERROR` | Unexpected internal error |

---

[← React Hooks](./react-hooks.md) · [Docs Hub](./README.md) · [Next: Troubleshooting →](./troubleshooting.md)
