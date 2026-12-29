import {
  afterEach,
  beforeEach,
  describe,
  expect,
  it,
  jest,
} from '@jest/globals';
import { Platform } from 'react-native';
import { EscposError } from '../errors';
import { Escpos, RasterImage, __setEscposNativeForTests } from '../escpos';
import type { EscposEncoder as NativeEscposEncoder } from '../escpos/EscposEncoder.nitro';
import type { TextRenderer as NativeTextRenderer } from '../escpos/TextRenderer.nitro';
import { Tsc, __setTscNativeForTests } from '../tsc';
import type { TscEncoder as NativeTscEncoder } from '../tsc/TscEncoder.nitro';

function bytesOf(str: string): ArrayBuffer {
  const arr = new Uint8Array(str.length);
  for (let i = 0; i < str.length; i += 1) {
    arr[i] = str.charCodeAt(i);
  }
  return arr.buffer;
}

function createMockEncoder(): jest.Mocked<NativeEscposEncoder> {
  return {
    name: 'EscposEncoder',
    version: '0.1.0',
    dispose: jest.fn(),
    equals: jest.fn(() => false),
    init: jest.fn(() => new Uint8Array([0x1b, 0x40]).buffer),
    feedLines: jest.fn((n: number) => new Uint8Array([0x1b, 0x64, n]).buffer),
    feedDots: jest.fn((n: number) => new Uint8Array([0x1b, 0x4a, n]).buffer),
    cut: jest.fn(
      (mode: number, feed: number) =>
        new Uint8Array([0x1b, 0x64, feed, 0x1d, 0x56, mode]).buffer
    ),
    drawer: jest.fn(() => new Uint8Array([0x1b, 0x70, 0, 50, 100]).buffer),
    beep: jest.fn(() => new Uint8Array([0x1b, 0x42, 1, 2]).buffer),
    selfTest: jest.fn(() => new Uint8Array([0x1f, 0x11, 0x04]).buffer),
    status: jest.fn((req: number) => new Uint8Array([0x10, 0x04, req]).buffer),
    hr: jest.fn(() => bytesOf('---\n')),
    text: jest.fn((content: string) => bytesOf(`${content}\n`)),
    row: jest.fn((l: string, r: string) => bytesOf(`${l}|${r}\n`)),
    tableJson: jest.fn(() => bytesOf('[TABLE]\n')),
    qr: jest.fn((data: string) => bytesOf(`[QR:${data}]`)),
    barcode: jest.fn((data: string) => bytesOf(`[BC:${data}]`)),
    encodeRaster: jest.fn(() => bytesOf('[RASTER]')),
    prepareImageBytes: jest.fn(async () => ({
      widthDots: 8,
      heightDots: 2,
      widthBytes: 1,
      data: new Uint8Array([0xff, 0x00]).buffer,
    })),
    prepareImageBase64: jest.fn(async () => ({
      widthDots: 8,
      heightDots: 2,
      widthBytes: 1,
      data: new Uint8Array([0xff, 0x00]).buffer,
    })),
    encodeImageBytes: jest.fn(async () => bytesOf('[IMG_BYTES]')),
    encodeImageBase64: jest.fn(async () => bytesOf('[IMG_B64]')),
  } as unknown as jest.Mocked<NativeEscposEncoder>;
}

describe('Escpos ReceiptBuilder', () => {
  const originalOs = Platform.OS;
  let mockNative: jest.Mocked<NativeEscposEncoder>;

  beforeEach(() => {
    Object.defineProperty(Platform, 'OS', {
      value: 'android',
      configurable: true,
    });
    mockNative = createMockEncoder();
    __setEscposNativeForTests(mockNative);
  });

  afterEach(() => {
    __setEscposNativeForTests(null);
    __setTscNativeForTests(null);
    Object.defineProperty(Platform, 'OS', {
      value: originalOs,
      configurable: true,
    });
  });

  it('supports .group() scoped style, .each(), and .if() with else branch', async () => {
    const items = [
      { name: 'Kopi', price: '18.000' },
      { name: 'Roti', price: '12.000' },
    ];
    const discount = 5000;
    const note: string | null = 'Tanpa gula';

    const bytes = await Escpos.receipt({ paper: 58 })
      .group({ align: 'center', bold: true }, (r) => {
        r.text('TOKO MAJU');
        r.text('Jl. Sudirman', { bold: false });
      })
      .text('After group')
      .each(items, (r, item) => {
        r.row(item.name, item.price);
      })
      .if(discount > 0, (r) => {
        r.row('Diskon', '-5.000');
      })
      .if(
        note,
        (r, text) => r.text(`Note: ${text}`),
        (r) => r.text('No note')
      )
      .cut()
      .build();

    expect(bytes.byteLength).toBeGreaterThan(0);
    // First text inside group inherited align=center (1), bold=true
    expect(mockNative.text).toHaveBeenNthCalledWith(
      1,
      'TOKO MAJU',
      expect.objectContaining({ align: 1, bold: true })
    );
    // Second text inside group inherited align=center (1), overrode bold=false
    expect(mockNative.text).toHaveBeenNthCalledWith(
      2,
      'Jl. Sudirman',
      expect.objectContaining({ align: 1, bold: false })
    );
    // Text after group reset to align=left (0), bold=false
    expect(mockNative.text).toHaveBeenNthCalledWith(
      3,
      'After group',
      expect.objectContaining({ align: 0, bold: false })
    );
    expect(mockNative.row).toHaveBeenCalledTimes(3);
  });

  it('allows buildSync() with prepared RasterImage and rejects raw images with ASYNC_REQUIRED', async () => {
    const logo = await Escpos.prepareImage(new Uint8Array([1, 2, 3]), {
      width: 240,
    });
    expect(logo).toBeInstanceOf(RasterImage);

    // Prepared RasterImage works synchronously
    const syncBytes = Escpos.receipt({ init: false })
      .image(logo)
      .text('OK')
      .buildSync();
    expect(syncBytes.byteLength).toBeGreaterThan(0);
    expect(mockNative.encodeRaster).toHaveBeenCalledTimes(1);

    // Raw base64 image requires async .build()
    const asyncReceipt = Escpos.receipt({ init: false }).image('base64data');
    expect(() => asyncReceipt.buildSync()).toThrow(EscposError);
    try {
      asyncReceipt.buildSync();
    } catch (err) {
      expect((err as EscposError).code).toBe('ASYNC_REQUIRED');
    }

    const asyncBytes = await asyncReceipt.build();
    expect(asyncBytes.byteLength).toBeGreaterThan(0);
    expect(mockNative.encodeImageBase64).toHaveBeenCalledTimes(1);
  });

  it('allows Escpos, Tsc, and TextRenderer on iOS while rejecting unsupported platforms', async () => {
    Object.defineProperty(Platform, 'OS', {
      value: 'ios',
      configurable: true,
    });

    const mockTextRenderer = {
      name: 'TextRenderer',
      dispose: jest.fn(),
      equals: jest.fn(() => false),
      renderText: jest.fn(async () => ({
        widthDots: 384,
        heightDots: 32,
        widthBytes: 48,
        data: new Uint8Array(48 * 32).buffer,
      })),
    } as unknown as jest.Mocked<NativeTextRenderer>;
    __setEscposNativeForTests(mockNative, mockTextRenderer);

    const mockTsc = {
      name: 'TscEncoder',
      dispose: jest.fn(),
      equals: jest.fn(() => false),
      encodeLabelJson: jest.fn(async () => bytesOf('SIZE 60 mm,40 mm\r\n')),
    } as unknown as jest.Mocked<NativeTscEncoder>;
    __setTscNativeForTests(mockTsc);

    const escposBytes = Escpos.receipt().text('Hello iOS').cut().buildSync();
    expect(escposBytes.byteLength).toBeGreaterThan(0);
    expect(mockNative.text).toHaveBeenCalledWith(
      'Hello iOS',
      expect.any(Object)
    );

    const tscBytes = await Tsc.label({
      paper: { widthMm: 60, heightMm: 40 },
      elements: [{ type: 'text', text: 'SKU-001', x: 10, y: 10 }],
    });
    expect(tscBytes.byteLength).toBeGreaterThan(0);
    expect(mockTsc.encodeLabelJson).toHaveBeenCalledTimes(1);

    const rendered = await Escpos.prepareText('こんにちは', {
      paper: 58,
      align: 'center',
      bold: true,
    });
    expect(rendered).toBeInstanceOf(RasterImage);
    expect(rendered.widthDots).toBe(384);
    expect(mockTextRenderer.renderText).toHaveBeenCalledWith(
      'こんにちは',
      expect.objectContaining({ widthDots: 384, align: 1, bold: true })
    );

    const rasterBytes = await Escpos.rasterText('مرحبا');
    expect(rasterBytes.byteLength).toBeGreaterThan(0);

    // Unsupported platforms (e.g. web) still reject cleanly
    Object.defineProperty(Platform, 'OS', {
      value: 'web',
      configurable: true,
    });
    __setEscposNativeForTests(null, null);
    await expect(Escpos.prepareText('こんにちは')).rejects.toMatchObject({
      code: 'UNSUPPORTED_PLATFORM',
    });
  });

  it('enforces uniform integer and range validation across Escpos, TextRenderer, and Tsc', async () => {
    // Fractions rejected consistently across numeric integer parameters
    expect(() => Escpos.feed(2.7)).toThrow(EscposError);
    expect(() =>
      Escpos.text('hi', { paper: { dotsPerLine: 575.9, charsPerLine: 48 } })
    ).toThrow(EscposError);
    expect(() => Escpos.qr('https://example.com', { size: 3.5 })).toThrow(
      EscposError
    );
    expect(() => Escpos.beep(10, 1)).toThrow(EscposError);

    // TextRenderer rejects out-of-range / non-finite / fractional width instead of silently clamping
    await expect(
      Escpos.prepareText('hi', { fontSize: 9999 })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(
      Escpos.prepareText('hi', { fontSize: Number.NaN })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(
      Escpos.prepareText('hi', { width: 384.5 })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(
      Escpos.prepareText('hi', { lineSpacing: 5 })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });

    // TSC rejects fractional or out-of-range values
    await expect(
      Tsc.label({
        paper: { widthMm: 50.5, heightMm: 30 },
        elements: [],
      })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(
      Tsc.label({
        paper: { widthMm: 50, heightMm: 30 },
        density: 20,
        elements: [],
      })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
  });

  it('rejects unsupported native-only options in explicit raster mode while allowing group inheritance', async () => {
    const mockTextRenderer = {
      name: 'TextRenderer',
      dispose: jest.fn(),
      equals: jest.fn(() => false),
      renderText: jest.fn(async () => ({
        widthDots: 320,
        heightDots: 32,
        widthBytes: 40,
        data: new Uint8Array(40 * 32).buffer,
      })),
    } as unknown as jest.Mocked<NativeTextRenderer>;
    __setEscposNativeForTests(mockNative, mockTextRenderer);

    // Explicit native-only options in raster mode throw INVALID_ARGUMENT even from untyped JS
    expect(() =>
      Escpos.receipt().text('hi', {
        mode: 'raster',
        encoding: 'gbk',
      } as unknown as Parameters<ReturnType<typeof Escpos.receipt>['text']>[1])
    ).toThrow(EscposError);

    expect(() =>
      Escpos.receipt().text('hi', {
        mode: 'raster',
        underline: 'double',
      } as unknown as Parameters<ReturnType<typeof Escpos.receipt>['text']>[1])
    ).toThrow(EscposError);

    // Inheriting native group defaults while explicitly switching a child line to raster succeeds
    // and forwards explicit width
    const bytes = await Escpos.receipt({ paper: 58 })
      .group({ encoding: 'cp437', underline: 'double' }, (r) => {
        r.text('日本語', { mode: 'raster', width: 320, fontSize: 28 });
      })
      .build();

    expect(bytes.byteLength).toBeGreaterThan(0);
    expect(mockTextRenderer.renderText).toHaveBeenCalledWith(
      '日本語',
      expect.objectContaining({
        widthDots: 320,
        fontSize: 28,
        underline: true,
      })
    );

    // Constructor options.width propagates to raster text calls
    mockTextRenderer.renderText.mockClear();
    await Escpos.receipt({ mode: 'raster', width: 200 }).text('Narrow').build();
    expect(mockTextRenderer.renderText).toHaveBeenCalledWith(
      'Narrow',
      expect.objectContaining({ widthDots: 200 })
    );

    // Cross-platform length cap (> 65,536 UTF-16 code units) rejects before native bridge
    await expect(Escpos.prepareText('a'.repeat(65_537))).rejects.toMatchObject({
      code: 'INVALID_ARGUMENT',
    });
  });
});
