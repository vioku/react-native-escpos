# TSC Label Printing

[← Bluetooth & Transports](./bluetooth-and-transport.md) · [Docs Hub](./README.md) · [Next: React Hooks →](./react-hooks.md)

---

`Tsc.label()` compiles a declarative `LabelSpec` into TSPL commands (including `BITMAP` raster images with inverted TSC polarity) inside Rust.

## Complete Shipping / Product Label Example

```ts
import { createBluetoothPrinter, Tsc } from '@vioku/react-native-escpos';

const labelBytes = await Tsc.label({
  paper: {
    widthMm: 40,
    heightMm: 30,
    gapMm: 2,
    gapOffsetMm: 0,
  },
  density: 8,       // 0–15
  speed: 4,         // inches/sec
  direction: 0,     // 0 = forward, 1 = backward
  reference: [0, 0],
  tear: true,
  copies: 1,
  elements: [
    {
      type: 'box',
      x: 4,
      y: 4,
      x2: 312,
      y2: 232,
      thickness: 2,
    },
    {
      type: 'text',
      text: 'Kopi Susu 250ml',
      x: 16,
      y: 16,
      font: '3',
      rotate: 0,
      xScale: 1,
      yScale: 1,
    },
    {
      type: 'bar',
      x: 16,
      y: 48,
      width: 280,
      height: 2,
    },
    {
      type: 'barcode',
      data: 'SKU-2026-001',
      x: 16,
      y: 64,
      format: '128',
      height: 50,
      readable: true,
      narrow: 2,
      wide: 2,
    },
    {
      type: 'qr',
      data: 'https://github.com/vioku/react-native-escpos',
      x: 210,
      y: 130,
      cellWidth: 4,
      level: 'M',
    },
    {
      type: 'image',
      source: logoPngBytes, // Uint8Array or base64 string
      x: 16,
      y: 140,
      width: 80,
      mode: 'overwrite',    // 'overwrite' | 'or' | 'xor'
    },
  ],
});

const printer = await createBluetoothPrinter('66:22:33:44:55:66');
await printer.print(labelBytes, { chunkSize: 512, delayMs: 10 });
await printer.disconnect();
```

## Supported Elements

| `type` | TSPL Command | Key Properties |
| --- | --- | --- |
| `'text'` | `TEXT` | `text`, `x`, `y`, `font`, `rotate`, `xScale`, `yScale` |
| `'qr'` | `QRCODE` | `data`, `x`, `y`, `cellWidth`, `level`, `rotate` |
| `'barcode'` | `BARCODE` | `data`, `x`, `y`, `format`, `height`, `readable`, `rotate`, `narrow`, `wide` |
| `'image'` | `BITMAP` | `source` (`Uint8Array \| string`), `x`, `y`, `width`, `mode` |
| `'box'` | `BOX` | `x`, `y`, `x2`, `y2`, `thickness` |
| `'bar'` | `BAR` | `x`, `y`, `width`, `height` |
| `'erase'` | `ERASE` | `x`, `y`, `width`, `height` |
| `'reverse'` | `REVERSE` | `x`, `y`, `width`, `height` |

---

[← Bluetooth & Transports](./bluetooth-and-transport.md) · [Docs Hub](./README.md) · [Next: React Hooks →](./react-hooks.md)
