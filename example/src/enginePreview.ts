import type { RasterImage } from '@vioku/react-native-escpos';

/**
 * Valid 32x32 RGBA PNG (border + diagonal X + horizontal grayscale gradient)
 * used for offline end-to-end QA of `Escpos.prepareImage()` and `Escpos.image()`.
 */
export const SAMPLE_TEST_PNG_BASE64 =
  'iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAYAAABzenr0AAABO0lEQVR4nN2Xra6EMBCFeQQkEotEIrFIJBKJRSKRWCQSicQikUgsEskrnM2ITW64h+U37WbFKDqnX1rOzNQwDAOa4wsBHMeB67rwPA++7yMIAoRhiCiKEMcxkiRBmqbIsgx5nqMoCpRliaqqUNc1mqZB27boug5932MYBozjeO4Enga4dAVPARy6AtM06YK7AExzWRYOYFkWTbgKwLTmef4MYNs2TTwLwDSmaToGIC5gAkcBWK644BSAuIAJ7QGwnLcNTwOIC5jgFgBb+7cOXAIQFzDhNQBbsy5ElwHEBWyDNwD7xirhLQBxwUYh+Rdbpfg2gLhgb/NPveARAHHB1uZ7zeg3ALRegdafUKsNtRYiJqysFDNBZc2ICSlrx0xA2UDCEpWNZCxB2VDKQulYvg6tD5OveJopDL0AL5znDjpcqDEGAAAAAElFTkSuQmCC';

const B64_CHARS =
  'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

/* eslint-disable no-bitwise */
function encodeBase64(bytes: Uint8Array): string {
  let out = '';
  const len = bytes.length;
  for (let i = 0; i < len; i += 3) {
    const b0 = bytes[i] ?? 0;
    const b1 = bytes[i + 1] ?? 0;
    const b2 = bytes[i + 2] ?? 0;
    const triplet = (b0 << 16) | (b1 << 8) | b2;
    out += B64_CHARS[(triplet >> 18) & 0x3f];
    out += B64_CHARS[(triplet >> 12) & 0x3f];
    out += i + 1 < len ? B64_CHARS[(triplet >> 6) & 0x3f] : '=';
    out += i + 2 < len ? B64_CHARS[triplet & 0x3f] : '=';
  }
  return out;
}

function writeU16LE(buf: Uint8Array, offset: number, value: number): void {
  buf[offset] = value & 0xff;
  buf[offset + 1] = (value >> 8) & 0xff;
}

function writeU32LE(buf: Uint8Array, offset: number, value: number): void {
  buf[offset] = value & 0xff;
  buf[offset + 1] = (value >> 8) & 0xff;
  buf[offset + 2] = (value >> 16) & 0xff;
  buf[offset + 3] = (value >> 24) & 0xff;
}
/* eslint-enable no-bitwise */

/**
 * Formats a `Uint8Array` into a compact hex + printable ASCII dump for QA inspection.
 */
export function bytesToHexDump(bytes: Uint8Array, maxBytes = 256): string {
  const limit = Math.min(bytes.length, maxBytes);
  const lines: string[] = [];

  for (let offset = 0; offset < limit; offset += 16) {
    const end = Math.min(offset + 16, limit);
    const hexParts: string[] = [];
    let ascii = '';

    for (let i = offset; i < offset + 16; i += 1) {
      if (i < end) {
        const b = bytes[i] ?? 0;
        hexParts.push(b.toString(16).padStart(2, '0'));
        ascii += b >= 0x20 && b <= 0x7e ? String.fromCharCode(b) : '.';
      } else {
        hexParts.push('  ');
        ascii += ' ';
      }
    }

    const addr = offset.toString(16).padStart(4, '0');
    lines.push(`${addr}: ${hexParts.join(' ')}  |${ascii}|`);
  }

  if (bytes.length > limit) {
    lines.push(`... (+${bytes.length - limit} more bytes)`);
  }

  return lines.join('\n');
}

/**
 * Wraps a 1-bit MSB-first `RasterImage` (`1 = black dot`, `0 = white paper`)
 * into a standard bottom-up 1-bit BMP `data:image/bmp;base64,...` URI so it
 * can be visually inspected directly inside React Native `<Image />`.
 */
export function rasterToBmpDataUri(raster: RasterImage): string {
  const { widthDots, heightDots, widthBytes, data } = raster;
  // BMP scanlines must be padded to a 4-byte boundary.
  const bmpRowStride = Math.ceil(widthBytes / 4) * 4;
  const pixelArraySize = bmpRowStride * heightDots;
  const headerSize = 14 + 40 + 8; // File header + DIB BITMAPINFOHEADER + 2-color palette
  const fileSize = headerSize + pixelArraySize;
  const bmp = new Uint8Array(fileSize);

  // BITMAPFILEHEADER (14 bytes)
  bmp[0] = 0x42; // 'B'
  bmp[1] = 0x4d; // 'M'
  writeU32LE(bmp, 2, fileSize);
  writeU32LE(bmp, 10, headerSize);

  // BITMAPINFOHEADER (40 bytes)
  writeU32LE(bmp, 14, 40);
  writeU32LE(bmp, 18, widthDots);
  writeU32LE(bmp, 22, heightDots); // positive = bottom-up rows (universally supported)
  writeU16LE(bmp, 26, 1); // planes
  writeU16LE(bmp, 28, 1); // 1 bit per pixel
  writeU32LE(bmp, 30, 0); // BI_RGB (uncompressed)
  writeU32LE(bmp, 34, pixelArraySize);
  writeU32LE(bmp, 38, 7992); // ~203 DPI in pixels/meter
  writeU32LE(bmp, 42, 7992);
  writeU32LE(bmp, 46, 2); // palette entries
  writeU32LE(bmp, 50, 2);

  // Color table (BGRA): index 0 = white paper, index 1 = black thermal ink
  bmp[54] = 0xff;
  bmp[55] = 0xff;
  bmp[56] = 0xff;
  bmp[57] = 0x00;
  bmp[58] = 0x00;
  bmp[59] = 0x00;
  bmp[60] = 0x00;
  bmp[61] = 0x00;

  // Copy scanlines bottom-up
  for (let dstY = 0; dstY < heightDots; dstY += 1) {
    const srcY = heightDots - 1 - dstY;
    const srcOffset = srcY * widthBytes;
    const dstOffset = headerSize + dstY * bmpRowStride;
    bmp.set(data.subarray(srcOffset, srcOffset + widthBytes), dstOffset);
  }

  return `data:image/bmp;base64,${encodeBase64(bmp)}`;
}
