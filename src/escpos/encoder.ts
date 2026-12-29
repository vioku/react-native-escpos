import { Platform } from 'react-native';
import { NitroModules, type HybridObject } from 'react-native-nitro-modules';
import { EscposError, toEscposError } from '../errors';
import { concatBytes, toArrayBuffer } from '../transport';
import type {
  EscposEncoder as NativeEscposEncoder,
  NativeImageOptions,
} from './EscposEncoder.nitro';
import type { TextRenderer as NativeTextRenderer } from './TextRenderer.nitro';
import {
  RasterImage,
  resolvePaper,
  type Align,
  type AlphaBackground,
  type BarcodeFormat,
  type BarcodeOptions,
  type CutOptions,
  type DitherMode,
  type DrawerOptions,
  type Encoding,
  type Font,
  type HriPosition,
  type ImageOptions,
  type ImageSource,
  type PaperConfig,
  type QrLevel,
  type QrMode,
  type QrOptions,
  type RasterTextOptions,
  type RowOptions,
  type StatusRequest,
  type TableSpec,
  type TextOptions,
  type Underline,
} from './types';

import {
  assertFiniteInRange,
  assertIntInRange,
  validatePaper,
} from './validation';

interface NativeAccessor<T> {
  get(): T;
  setForTests(mock: T | null): void;
}

function createHybridAccessor<
  T extends HybridObject<{
    ios?: 'swift' | 'c++';
    android?: 'kotlin' | 'c++';
  }>,
>(hybridName: string, label: string): NativeAccessor<T> {
  let cached: T | null = null;
  return {
    get(): T {
      if (Platform.OS !== 'android' && Platform.OS !== 'ios') {
        throw new EscposError(
          'UNSUPPORTED_PLATFORM',
          `@vioku/react-native-escpos ${label} only supports Android and iOS (current platform: ${Platform.OS})`
        );
      }
      if (!cached) {
        cached = NitroModules.createHybridObject<T>(hybridName);
      }
      return cached;
    },
    setForTests(mock: T | null): void {
      cached = mock;
    },
  };
}

const nativeEncoder = createHybridAccessor<NativeEscposEncoder>(
  'EscposEncoder',
  'encoder'
);
const nativeTextRenderer = createHybridAccessor<NativeTextRenderer>(
  'TextRenderer',
  'TextRenderer'
);

/** @internal Reset or inject native encoder instance (for unit tests). */
export function __setEscposNativeForTests(
  mock: NativeEscposEncoder | null,
  textRendererMock: NativeTextRenderer | null = null
): void {
  nativeEncoder.setForTests(mock);
  nativeTextRenderer.setForTests(textRendererMock);
}

const ALIGN_MAP: Record<Align, number> = { left: 0, center: 1, right: 2 };
const FONT_MAP: Record<Font, number> = { A: 0, B: 1 };
const ENCODING_MAP: Record<Encoding, number> = {
  cp437: 0,
  cp850: 1,
  cp1252: 2,
  gbk: 3,
  shift_jis: 4,
  utf8: 5,
  auto: 6,
};
const QR_LEVEL_MAP: Record<QrLevel, number> = { L: 0, M: 1, Q: 2, H: 3 };
const QR_MODE_MAP: Record<QrMode, number> = { native: 0, raster: 1 };
const BARCODE_FORMAT_MAP: Record<BarcodeFormat, number> = {
  'upc-a': 65,
  'upc-e': 66,
  'ean13': 67,
  'ean8': 68,
  'code39': 69,
  'itf': 70,
  'codabar': 71,
  'code93': 72,
  'code128': 73,
};
const HRI_POS_MAP: Record<HriPosition, number> = {
  none: 0,
  above: 1,
  below: 2,
  both: 3,
};
const DITHER_MAP: Record<DitherMode, number> = {
  'threshold': 0,
  'floyd-steinberg': 1,
  'atkinson': 2,
};
const BG_MAP: Record<AlphaBackground, number> = { white: 0, black: 1 };
const STATUS_MAP: Record<StatusRequest, number> = {
  printer: 1,
  offline: 2,
  error: 3,
  paperRoll: 4,
};

function mapUnderline(u: Underline | undefined): number {
  if (!u || u === 'none') {
    return 0;
  }
  if (u === true || u === 'single') {
    return 1;
  }
  return 2;
}

function mapCut(cut: boolean | CutOptions | undefined): {
  mode: number;
  feedLines: number;
} {
  if (!cut) {
    return { mode: -1, feedLines: 0 };
  }
  if (cut === true) {
    return { mode: 1, feedLines: 3 };
  }
  const feedLines = assertIntInRange(
    cut.feedLines ?? 3,
    0,
    255,
    'cut.feedLines'
  );
  return {
    mode: cut.mode === 'full' ? 0 : 1,
    feedLines,
  };
}

function toNativeImageOptions(options?: ImageOptions): NativeImageOptions {
  const paper = validatePaper(resolvePaper(options?.paper));
  const width =
    options?.width !== undefined
      ? assertIntInRange(options.width, 1, 65535, 'width')
      : 0;
  const threshold = assertIntInRange(
    options?.threshold ?? 128,
    0,
    255,
    'threshold'
  );
  const maxBandHeight = assertIntInRange(
    options?.maxBandHeight ?? 256,
    0,
    65535,
    'maxBandHeight'
  );
  const cut = mapCut(options?.cut);
  return {
    width,
    dotsPerLine: paper.dotsPerLine,
    charsPerLine: paper.charsPerLine,
    align: ALIGN_MAP[options?.align ?? 'center'],
    dither: DITHER_MAP[options?.dither ?? 'floyd-steinberg'],
    threshold,
    maxBandHeight,
    background: BG_MAP[options?.background ?? 'white'],
    cutMode: cut.mode,
    cutFeedLines: cut.feedLines,
  };
}

export const EscposCore = {
  version(): string {
    try {
      return nativeEncoder.get().version;
    } catch (err) {
      throw toEscposError(err);
    }
  },

  init(): Uint8Array {
    try {
      return new Uint8Array(nativeEncoder.get().init());
    } catch (err) {
      throw toEscposError(err);
    }
  },

  feed(lines = 1): Uint8Array {
    try {
      const validLines = assertIntInRange(lines, 0, 255, 'lines');
      return new Uint8Array(nativeEncoder.get().feedLines(validLines));
    } catch (err) {
      throw toEscposError(err);
    }
  },

  feedDots(dots: number): Uint8Array {
    try {
      const validDots = assertIntInRange(dots, 0, 255, 'dots');
      return new Uint8Array(nativeEncoder.get().feedDots(validDots));
    } catch (err) {
      throw toEscposError(err);
    }
  },

  /**
   * Synchronously encodes native ROM text commands (fast, runs on JS thread via JSI).
   */
  text(content: string, options?: TextOptions): Uint8Array {
    try {
      const size = options?.size ?? 1;
      const [rawW, rawH] = Array.isArray(size) ? size : [size, size];
      const sizeWidth = assertIntInRange(rawW, 1, 8, 'size[0]');
      const sizeHeight = assertIntInRange(rawH, 1, 8, 'size[1]');
      const paper = validatePaper(resolvePaper(options?.paper));
      const wrapWidth =
        options?.wrap === true
          ? paper.charsPerLine
          : typeof options?.wrap === 'number'
            ? assertIntInRange(options.wrap, 0, 65535, 'wrap')
            : 0;
      const codePageNumber =
        options?.codePageNumber !== undefined
          ? assertIntInRange(options.codePageNumber, 0, 255, 'codePageNumber')
          : -1;

      const buf = nativeEncoder.get().text(content, {
        align: ALIGN_MAP[options?.align ?? 'left'],
        bold: options?.bold ?? false,
        underline: mapUnderline(options?.underline),
        invert: options?.invert ?? false,
        rotate: options?.rotate ?? false,
        font: FONT_MAP[options?.font ?? 'A'],
        sizeWidth,
        sizeHeight,
        encoding: ENCODING_MAP[options?.encoding ?? 'cp437'],
        codePageNumber,
        wrapWidth,
        newline: options?.newline ?? true,
      });
      return new Uint8Array(buf);
    } catch (err) {
      throw toEscposError(err);
    }
  },

  hr(char = '-', options?: { paper?: PaperConfig }): Uint8Array {
    try {
      const codePoint = char.codePointAt(0);
      if (codePoint === undefined) {
        throw new EscposError(
          'INVALID_ARGUMENT',
          'hr character must not be empty'
        );
      }
      const paper = validatePaper(resolvePaper(options?.paper));
      return new Uint8Array(
        nativeEncoder.get().hr(codePoint, paper.dotsPerLine, paper.charsPerLine)
      );
    } catch (err) {
      throw toEscposError(err);
    }
  },

  row(left: string, right: string, options?: RowOptions): Uint8Array {
    try {
      const paper = validatePaper(resolvePaper(options?.paper));
      const gap = assertIntInRange(options?.gap ?? 1, 0, 255, 'gap');
      const codePageNumber =
        options?.codePageNumber !== undefined
          ? assertIntInRange(options.codePageNumber, 0, 255, 'codePageNumber')
          : -1;
      const buf = nativeEncoder.get().row(left, right, {
        dotsPerLine: paper.dotsPerLine,
        charsPerLine: paper.charsPerLine,
        bold: options?.bold ?? false,
        underline: mapUnderline(options?.underline),
        invert: options?.invert ?? false,
        font: FONT_MAP[options?.font ?? 'A'],
        encoding: ENCODING_MAP[options?.encoding ?? 'cp437'],
        codePageNumber,
        gap,
      });
      return new Uint8Array(buf);
    } catch (err) {
      throw toEscposError(err);
    }
  },

  /**
   * Synchronously lays out and encodes a multi-column table in Rust (runs on JS thread
   * so `ReceiptBuilder.buildSync()` stays synchronous; keep very large tables reasonable in row count).
   */
  table(spec: TableSpec): Uint8Array {
    try {
      const paper = validatePaper(resolvePaper(spec.paper));
      const columnGap = assertIntInRange(
        spec.columnGap ?? 1,
        0,
        255,
        'columnGap'
      );
      const codePageNumber =
        spec.codePageNumber !== undefined
          ? assertIntInRange(spec.codePageNumber, 0, 255, 'codePageNumber')
          : null;
      for (let i = 0; i < spec.columns.length; i += 1) {
        const colWidth = spec.columns[i]?.width;
        if (colWidth !== undefined) {
          assertIntInRange(colWidth, 1, 65535, `columns[${i}].width`);
        }
      }
      const payload = JSON.stringify({
        columns: spec.columns,
        rows: spec.rows,
        dotsPerLine: paper.dotsPerLine,
        charsPerLine: paper.charsPerLine,
        separator: spec.separator === false ? null : (spec.separator ?? '-'),
        columnGap,
        headerBold: spec.headerBold ?? true,
        encoding: spec.encoding ?? 'cp437',
        codePageNumber,
      });
      return new Uint8Array(nativeEncoder.get().tableJson(payload));
    } catch (err) {
      throw toEscposError(err);
    }
  },

  /**
   * Synchronously encodes a QR code (`native` printer command or `raster` bitmap).
   * Note: `mode: 'raster'` generates the QR bitmap synchronously in Rust on the JS thread.
   */
  qr(data: string, options?: QrOptions): Uint8Array {
    try {
      const size = assertIntInRange(options?.size ?? 6, 1, 16, 'qr.size');
      const buf = nativeEncoder.get().qr(data, {
        size,
        level: QR_LEVEL_MAP[options?.level ?? 'M'],
        align: ALIGN_MAP[options?.align ?? 'center'],
        mode: QR_MODE_MAP[options?.mode ?? 'native'],
      });
      return new Uint8Array(buf);
    } catch (err) {
      throw toEscposError(err);
    }
  },

  barcode(data: string, options?: BarcodeOptions): Uint8Array {
    try {
      const width = assertIntInRange(
        options?.width ?? 2,
        2,
        6,
        'barcode.width'
      );
      const height = assertIntInRange(
        options?.height ?? 64,
        1,
        255,
        'barcode.height'
      );
      const buf = nativeEncoder.get().barcode(data, {
        format: BARCODE_FORMAT_MAP[options?.format ?? 'code128'],
        width,
        height,
        hriPosition: HRI_POS_MAP[options?.hriPosition ?? 'below'],
        hriFont: FONT_MAP[options?.hriFont ?? 'A'],
        align: ALIGN_MAP[options?.align ?? 'center'],
      });
      return new Uint8Array(buf);
    } catch (err) {
      throw toEscposError(err);
    }
  },

  cut(options?: CutOptions): Uint8Array {
    try {
      const cut = mapCut(options ?? true);
      return new Uint8Array(nativeEncoder.get().cut(cut.mode, cut.feedLines));
    } catch (err) {
      throw toEscposError(err);
    }
  },

  drawer(options?: DrawerOptions): Uint8Array {
    try {
      const pin = assertIntInRange(options?.pin ?? 0, 0, 1, 'drawer.pin');
      const onMs = assertIntInRange(
        options?.onMs ?? 100,
        0,
        65535,
        'drawer.onMs'
      );
      const offMs = assertIntInRange(
        options?.offMs ?? 200,
        0,
        65535,
        'drawer.offMs'
      );
      return new Uint8Array(nativeEncoder.get().drawer(pin, onMs, offMs));
    } catch (err) {
      throw toEscposError(err);
    }
  },

  beep(count = 1, durationUnits = 2): Uint8Array {
    try {
      const validCount = assertIntInRange(count, 1, 9, 'beep.count');
      const validDuration = assertIntInRange(
        durationUnits,
        1,
        9,
        'beep.durationUnits'
      );
      return new Uint8Array(
        nativeEncoder.get().beep(validCount, validDuration)
      );
    } catch (err) {
      throw toEscposError(err);
    }
  },

  selfTest(): Uint8Array {
    try {
      return new Uint8Array(nativeEncoder.get().selfTest());
    } catch (err) {
      throw toEscposError(err);
    }
  },

  status(request: StatusRequest = 'paperRoll'): Uint8Array {
    try {
      return new Uint8Array(nativeEncoder.get().status(STATUS_MAP[request]));
    } catch (err) {
      throw toEscposError(err);
    }
  },

  raw(bytes: Uint8Array): Uint8Array {
    return bytes;
  },

  concat: concatBytes,

  /**
   * Synchronously encodes a pre-decoded `RasterImage` (from `prepareImage()` / `prepareText()`)
   * into ESC/POS `GS v 0` raster bytes on the JS thread (zero decode/dither work).
   */
  encodeRaster(raster: RasterImage, options?: ImageOptions): Uint8Array {
    try {
      const widthDots = assertIntInRange(
        raster.widthDots,
        1,
        65535,
        'raster.widthDots'
      );
      const heightDots = assertIntInRange(
        raster.heightDots,
        1,
        65535,
        'raster.heightDots'
      );
      const widthBytes = assertIntInRange(
        raster.widthBytes,
        1,
        65535,
        'raster.widthBytes'
      );
      const maxBandHeight = assertIntInRange(
        options?.maxBandHeight ?? 256,
        0,
        65535,
        'maxBandHeight'
      );
      const cut = mapCut(options?.cut);
      const buf = nativeEncoder
        .get()
        .encodeRaster(
          toArrayBuffer(raster.data),
          widthDots,
          heightDots,
          widthBytes,
          ALIGN_MAP[options?.align ?? 'center'],
          maxBandHeight,
          cut.mode,
          cut.feedLines
        );
      return new Uint8Array(buf);
    } catch (err) {
      throw toEscposError(err);
    }
  },

  /**
   * Decodes, resizes, and dithers a PNG/JPEG image off the JS thread into a reusable `RasterImage`.
   */
  async prepareImage(
    source: Uint8Array | string,
    options?: ImageOptions
  ): Promise<RasterImage> {
    try {
      const nativeOpts = toNativeImageOptions(options);
      const res =
        typeof source === 'string'
          ? await nativeEncoder.get().prepareImageBase64(source, nativeOpts)
          : await nativeEncoder
              .get()
              .prepareImageBytes(toArrayBuffer(source), nativeOpts);
      return new RasterImage(
        res.widthDots,
        res.heightDots,
        res.widthBytes,
        new Uint8Array(res.data)
      );
    } catch (err) {
      throw toEscposError(err, 'INVALID_IMAGE');
    }
  },

  /**
   * Encodes a PNG/JPEG (`Uint8Array` or base64 `string`) off the JS thread, or encodes a cached
   * `RasterImage` directly into ESC/POS raster bytes.
   */
  async image(
    source: ImageSource,
    options?: ImageOptions
  ): Promise<Uint8Array> {
    if (source instanceof RasterImage) {
      return EscposCore.encodeRaster(source, options);
    }
    try {
      const nativeOpts = toNativeImageOptions(options);
      const buf =
        typeof source === 'string'
          ? await nativeEncoder.get().encodeImageBase64(source, nativeOpts)
          : await nativeEncoder
              .get()
              .encodeImageBytes(toArrayBuffer(source), nativeOpts);
      return new Uint8Array(buf);
    } catch (err) {
      throw toEscposError(err, 'INVALID_IMAGE');
    }
  },

  /**
   * Renders arbitrary Unicode text (Japanese, Chinese, Korean, Hindi, Arabic, Thai, Color Emoji)
   * off the JS thread into a reusable `RasterImage` using the platform's native text layout engine
   * (Android StaticLayout / iOS CoreText).
   */
  async prepareText(
    content: string,
    options?: RasterTextOptions
  ): Promise<RasterImage> {
    try {
      const paper = validatePaper(resolvePaper(options?.paper));
      const widthDots = assertIntInRange(
        options?.width ?? paper.dotsPerLine,
        8,
        2048,
        'width'
      );
      const fontSize = assertFiniteInRange(
        options?.fontSize ?? 24,
        8,
        160,
        'fontSize'
      );
      const lineSpacing = assertFiniteInRange(
        options?.lineSpacing ?? 1.15,
        0.8,
        3.0,
        'lineSpacing'
      );
      const res = await nativeTextRenderer.get().renderText(content, {
        widthDots,
        fontSize,
        bold: options?.bold ?? false,
        underline: mapUnderline(options?.underline) > 0,
        invert: options?.invert ?? false,
        align: ALIGN_MAP[options?.align ?? 'left'],
        lineSpacing,
      });
      return new RasterImage(
        res.widthDots,
        res.heightDots,
        res.widthBytes,
        new Uint8Array(res.data)
      );
    } catch (err) {
      throw toEscposError(err, 'INVALID_IMAGE');
    }
  },

  /**
   * Renders arbitrary Unicode text off the JS thread directly to ESC/POS `GS v 0` raster bytes.
   * Works on any thermal printer regardless of firmware font ROM.
   */
  async rasterText(
    content: string,
    options?: RasterTextOptions
  ): Promise<Uint8Array> {
    const maxBandHeight = assertIntInRange(
      options?.maxBandHeight ?? 256,
      0,
      65535,
      'maxBandHeight'
    );
    const raster = await EscposCore.prepareText(content, options);
    return EscposCore.encodeRaster(raster, {
      align: 'left', // Alignment is already rendered inside the full-width bitmap
      maxBandHeight,
      cut: options?.cut,
    });
  },
};
