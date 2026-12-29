# Multilingual Text & Images

[← Receipt Builder](./receipt-builder.md) · [Docs Hub](./README.md) · [Next: Bluetooth & Transports →](./bluetooth-and-transport.md)

---

## 1. Native Text Encodings (Printer ROM)

For fast printing on printers that include the required code page in firmware ROM:

```ts
import { Escpos } from '@vioku/react-native-escpos';

Escpos.text('Terima kasih! Rp 50.000', { encoding: 'cp437' });
Escpos.text('Café Crème €5,50 £4.20', { encoding: 'cp1252' });
Escpos.text('拿铁咖啡 25元', { encoding: 'gbk' });       // automatically wraps FS & / FS .
Escpos.text('コーヒー 350円', { encoding: 'shift_jis' });
Escpos.text('Auto detect', { encoding: 'auto' });        // cp437 -> cp1252 -> utf8

// Override ESC t n code page number for non-standard printer mappings
Escpos.text('Custom page', { encoding: 'cp850', codePageNumber: 2 });
```

Supported values: `'cp437'`, `'cp850'`, `'cp1252'`, `'gbk'`, `'shift_jis'`, `'utf8'`, `'auto'`.

---

## 2. Universal Raster Text (Any Language on Any Printer)

Most thermal printers only ship with ASCII/Latin firmware ROMs. For **Japanese, Chinese, Korean, Hindi (Devanagari), Thai, Arabic (RTL), or Emoji** to print reliably on *any* printer, use `mode: 'raster'` inside `ReceiptBuilder` (or `Escpos.rasterText()`):

```ts
const receipt = await Escpos.receipt({ paper: 58 })
  // Scoped raster mode for an entire multilingual section
  .group({ mode: 'raster', fontSize: 24 }, (r) => {
    r.text('コーヒー 350円 ありがとう');
    r.text('拿铁咖啡 25元 谢谢惠顾');
    r.text('아메리카노 4,500원 감사합니다');
    r.text('कॉफी ₹150 धन्यवाद');
    r.text('กาแฟเย็น 60 บาท ขอบคุณ');
    r.text('قهوة عربية ١٥ ريال شكراً', { align: 'right' });
  })
  .cut()
  .build();
```

### Caching Repeated Multilingual Headers (`Escpos.prepareText`)

If you print the same multilingual header or footer on every receipt, render it **once** and reuse it synchronously:

```ts
const headerRaster = await Escpos.prepareText('東京コーヒー店\nご来店ありがとうございます', {
  paper: 58,
  align: 'center',
  bold: true,
  fontSize: 26,
});

// Zero render cost per transaction — even works with buildSync()!
const bytes = Escpos.receipt({ paper: 58 })
  .image(headerRaster)
  .hr('-')
  .row('Latte', '¥550')
  .cut()
  .buildSync();
```

### Cross-Platform Notes & Limits (`prepareText` / `rasterText`)

- **OS Text Engines & Fonts:** Android renders via `StaticLayout` (Roboto / Noto fallback) and iOS renders via `CoreText` (San Francisco / Apple fallback). Because system fonts differ, raster text bytes are validated per-platform rather than byte-identical across OSes (while `prepareImage` / `image` run in pure Rust and are byte-identical across Android and iOS).
- **Color Emoji:** Both Android and iOS keep monochrome text sharp at threshold `160` while applying chroma-boosted **4×4 Bayer ordered dithering** to chromatic pixels (Color Emoji like `🟡`, `😀`, `☕`) so bright emojis retain shape and detail instead of disappearing or turning into solid black blocks.
- **RTL Alignment Parity:** `align: 'left'` and `align: 'right'` always map to physical left and physical right on both Android and iOS, even on Arabic or Hebrew RTL paragraphs.
- **Validation & Safety Caps:** Numeric options are validated strictly in JS (`width`: integer `8–2048`, `fontSize`: `8–160`, `lineSpacing`: `0.8–3.0`; non-finite/out-of-range inputs throw `EscposError('INVALID_ARGUMENT')`). On iOS, `CoreTextRasterizer` additionally enforces OOM safety ceilings (`65,536` UTF-16 code units, `16,384` max height dots, and `16,777,216` max pixels ≈ 64 MB temporary RGBA buffer); Android currently relies on OS bitmap allocation limits.

---

## 3. Printing Images (PNG / JPEG)

### Caching Store Logos (`Escpos.prepareImage`) — Recommended for POS

Avoid re-decoding and re-dithering the same store logo on every transaction:

```ts
// 1. Decode, composite alpha onto white, resize & dither ONCE (e.g. at app startup)
const logo = await Escpos.prepareImage(logoBytesOrBase64, {
  width: 240,
  dither: 'floyd-steinberg', // 'threshold' | 'floyd-steinberg' | 'atkinson'
  background: 'white',       // prevents transparent PNGs from printing as black boxes
});

// 2. Reuse across receipts with 0ms decode overhead
const receipt = Escpos.receipt({ paper: 58 })
  .image(logo, { align: 'center' })
  .text('TOKO MAJU', { align: 'center', bold: true })
  .cut()
  .buildSync();
```

### One-Off Images

`image()` accepts raw PNG/JPEG `Uint8Array`, base64 `string` (with or without `data:image/png;base64,` prefix), or a cached `RasterImage`:

```ts
const receipt = await Escpos.receipt({ paper: 58 })
  .image(rawPngBytes, {
    width: 384,
    align: 'center',
    dither: 'atkinson',      // crisp high-contrast dithering for thermal paper
    maxBandHeight: 256,      // splits tall images into 256px GS v 0 bands to protect printer RAM
    background: 'white',
  })
  .cut()
  .build();
```

### Choosing a Dither Mode

| Mode | Best For |
| --- | --- |
| `'threshold'` | Crisp black-and-white logos, icons, QR/barcodes, line art |
| `'floyd-steinberg'` | Photographs and smooth gradients (default) |
| `'atkinson'` | High-contrast artwork and photos on thermal paper (cleaner highlights) |

---

[← Receipt Builder](./receipt-builder.md) · [Docs Hub](./README.md) · [Next: Bluetooth & Transports →](./bluetooth-and-transport.md)
