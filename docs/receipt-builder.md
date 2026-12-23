# Receipt Builder

[← Getting Started](./getting-started.md) · [Docs Hub](./README.md) · [Next: Multilingual & Images →](./multilingual-and-images.md)

---

`Escpos.receipt()` provides a fluent, strongly-typed builder that compiles an entire receipt into a **single `Uint8Array`**.

## Design Conventions

1. **Consistent callback parameter order** — `.group()`, `.each()`, and `.if()` always pass the builder `r` as the **first parameter**.
2. **`void` callbacks** — you never need to `return r` inside callbacks.
3. **Stateless & self-closing** — every command resets its formatting attributes automatically, and receipts begin with `ESC @` (printer init) by default.

---

## Paper Configuration

```ts
// Standard 58mm roll (384 dots/line, 32 chars/line)
Escpos.receipt({ paper: 58 });

// Standard 80mm roll (576 dots/line, 48 chars/line)
Escpos.receipt({ paper: 80 });

// Custom printer dimensions (e.g. Font B 42 chars/line)
Escpos.receipt({
  paper: { dotsPerLine: 384, charsPerLine: 42 },
});
```

---

## `.group()`, `.each()`, and `.if()`

### `.group()` — Structure, Scoped Styling & Reusable Templates

```ts
import { Escpos, type ReceiptBuilder } from '@vioku/react-native-escpos';

// Reusable sub-template
const storeHeader = (name: string, address: string) => (r: ReceiptBuilder) => {
  r.text(name, { bold: true, size: [2, 2] });
  r.text(address);
};

const receipt = Escpos.receipt({ paper: 58 })
  // Scoped style defaults: align='center' applies to every line inside,
  // then automatically resets when exiting the group.
  .group({ align: 'center' }, storeHeader('TOKO MAJU', 'Jl. Sudirman No. 10'))
  .hr('=')
  // Plain grouping for readability
  .group((r) => {
    r.text('ORDER DETAILS', { bold: true });
    r.each(order.items, (r2, item, index) => {
      r2.row(`${index + 1}. ${item.name} x${item.qty}`, formatRp(item.subtotal));
    });
  })
  .hr('-')
  // Conditional with boolean
  .if(order.discount > 0, (r) => {
    r.row('Discount', `-${formatRp(order.discount)}`);
  })
  // Conditional with type-narrowing + optional else branch
  .if(
    order.note,
    (r, note) => r.text(`Note: ${note}`),
    (r) => r.text('Thank you for your order!')
  )
  .row('TOTAL', formatRp(order.total), { bold: true })
  .cut({ mode: 'partial', feedLines: 3 });
```

You can also mix normal `if` / `switch` statements because every method mutates and returns `this`:

```ts
const r = Escpos.receipt({ paper: 58 }).text('TOKO MAJU', { align: 'center' });
if (order.type === 'delivery') {
  r.text(`Courier: ${order.courier}`);
} else if (order.tableNo) {
  r.text(`Table: ${order.tableNo}`);
}
const bytes = await r.cut().build();
```

---

## Tables (`table`)

Columns without an explicit `width` automatically share the remaining printable width of `paper`. Long cells wrap cleanly without overflowing.

```ts
const bytes = await Escpos.receipt({ paper: 58 })
  .table({
    columns: [
      { header: 'Item', align: 'left' }, // auto-width
      { header: 'Qty', width: 3, align: 'right' },
      { header: 'Subtotal', width: 10, align: 'right' },
    ],
    rows: [
      ['Kopi Susu Gula Aren', '2', 'Rp 36.000'],
      ['Butter Croissant', '1', 'Rp 22.000'],
    ],
    separator: '-',
    headerBold: true,
  })
  .cut()
  .build();
```

---

## QR Codes & 1D Barcodes

### QR Code (`native` vs `raster`)

Some budget thermal printers do not support native ESC/POS `GS ( k` QR commands. Switch to `mode: 'raster'` to render the QR bitmap inside Rust (`GS v 0`):

```ts
const bytes = await Escpos.receipt({ paper: 58 })
  // Printer-native QR (compact, fast)
  .qr('https://github.com/vioku/react-native-escpos', { size: 6, level: 'M', align: 'center' })
  // Universal raster QR fallback (works on all printers)
  .qr('https://github.com/vioku/react-native-escpos', { size: 6, level: 'M', align: 'center', mode: 'raster' })
  .cut()
  .build();
```

### 1D Barcodes

Supported formats: `'upc-a'`, `'upc-e'`, `'ean13'`, `'ean8'`, `'code39'`, `'itf'`, `'codabar'`, `'code93'`, `'code128'`.

```ts
const bytes = await Escpos.receipt({ paper: 58 })
  .barcode('INV-2026-001', {
    format: 'code128', // automatically prepends {B code set if omitted
    width: 2,          // 2–6
    height: 64,        // 1–255
    hriPosition: 'below',
    hriFont: 'A',
    align: 'center',
  })
  .cut()
  .build();
```

---

## `.build()` vs `.buildSync()`

| Method | Return Type | When to Use |
| --- | --- | --- |
| `.build()` | `Promise<Uint8Array>` | **Default recommended** — handles both sync commands and async commands (raw `.image()` or `mode: 'raster'` text). |
| `.buildSync()` | `Uint8Array` | Pure sync receipts (native text, tables, QR, barcodes, and pre-cached `RasterImage` from `Escpos.prepareImage()` / `Escpos.prepareText()`). Throws `EscposError('ASYNC_REQUIRED')` if any un-prepared async op is queued. |

---

## Stateless Low-Level API

Every command is also available as a standalone stateless function:

```ts
const job = Escpos.concat([
  Escpos.init(),
  Escpos.text('TOKO MAJU', { align: 'center', bold: true }),
  Escpos.hr('='),
  Escpos.row('Total', 'Rp 50.000', { bold: true }),
  Escpos.drawer({ pin: 0, onMs: 100, offMs: 200 }),
  Escpos.beep(2, 2),
  Escpos.cut({ mode: 'partial', feedLines: 3 }),
]);
```

---

[← Getting Started](./getting-started.md) · [Docs Hub](./README.md) · [Next: Multilingual & Images →](./multilingual-and-images.md)
