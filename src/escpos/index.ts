import { Platform } from 'react-native';
import { NitroModules } from 'react-native-nitro-modules';
import { EscposError, toEscposError } from '../errors';
import { concatBytes, toArrayBuffer } from '../transport';
import type {
  EscposEncoder as NativeEscposEncoder,
  NativeImageOptions,
} from './EscposEncoder.nitro';
import type { TextRenderer as NativeTextRenderer } from './TextRenderer.nitro';
import { ReceiptBuilder, type ReceiptOptions } from './receipt';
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

let cachedNative: NativeEscposEncoder | null = null;
let cachedTextRenderer: NativeTextRenderer | null = null;

function getNative(): NativeEscposEncoder {
  if (Platform.OS !== 'android') {
    throw new EscposError(
      'UNSUPPORTED_PLATFORM',
      `@vioku/react-native-escpos only supports Android (current platform: ${Platform.OS})`
    );
  }
  if (!cachedNative) {
    cachedNative =
      NitroModules.createHybridObject<NativeEscposEncoder>('EscposEncoder');
  }
  return cachedNative;
}

function getTextRenderer(): NativeTextRenderer {
  if (Platform.OS !== 'android') {
    throw new EscposError(
      'UNSUPPORTED_PLATFORM',
      `@vioku/react-native-escpos only supports Android (current platform: ${Platform.OS})`
    );
  }
  if (!cachedTextRenderer) {
    cachedTextRenderer =
      NitroModules.createHybridObject<NativeTextRenderer>('TextRenderer');
  }
  return cachedTextRenderer;
}

/** @internal Reset or inject native encoder instance (for unit tests). */
export function __setEscposNativeForTests(
  mock: NativeEscposEncoder | null,
  textRendererMock: NativeTextRenderer | null = null
): void {
  cachedNative = mock;
  cachedTextRenderer = textRendererMock;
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
  return {
    mode: cut.mode === 'full' ? 0 : 1,
    feedLines: cut.feedLines ?? 3,
  };
}

function toNativeImageOptions(options?: ImageOptions): NativeImageOptions {
  const paper = resolvePaper(options?.paper);
  const cut = mapCut(options?.cut);
  return {
    width: options?.width ?? 0,
    dotsPerLine: paper.dotsPerLine,
    charsPerLine: paper.charsPerLine,
    align: ALIGN_MAP[options?.align ?? 'center'],
    dither: DITHER_MAP[options?.dither ?? 'floyd-steinberg'],
    threshold: options?.threshold ?? 128,
    maxBandHeight: options?.maxBandHeight ?? 256,
    background: BG_MAP[options?.background ?? 'white'],
    cutMode: cut.mode,
    cutFeedLines: cut.feedLines,
  };
}

export const Escpos = {
  version(): string {
    try {
      return getNative().version;
    } catch (err) {
      throw toEscposError(err);
    }
  },

  init(): Uint8Array {
    try {
      return new Uint8Array(getNative().init());
    } catch (err) {
      throw toEscposError(err);
    }
  },

  feed(lines = 1): Uint8Array {
    try {
      return new Uint8Array(getNative().feedLines(lines));
    } catch (err) {
      throw toEscposError(err);
    }
  },

  feedDots(dots: number): Uint8Array {
    try {
      return new Uint8Array(getNative().feedDots(dots));
    } catch (err) {
      throw toEscposError(err);
    }
  },

  text(content: string, options?: TextOptions): Uint8Array {
    try {
      const size = options?.size ?? 1;
      const [sizeWidth, sizeHeight] = Array.isArray(size) ? size : [size, size];
      const paper = resolvePaper(options?.paper);
      const wrapWidth =
        options?.wrap === true
          ? paper.charsPerLine
          : typeof options?.wrap === 'number'
            ? options.wrap
            : 0;

      const buf = getNative().text(content, {
        align: ALIGN_MAP[options?.align ?? 'left'],
        bold: options?.bold ?? false,
        underline: mapUnderline(options?.underline),
        invert: options?.invert ?? false,
        rotate: options?.rotate ?? false,
        font: FONT_MAP[options?.font ?? 'A'],
        sizeWidth,
        sizeHeight,
        encoding: ENCODING_MAP[options?.encoding ?? 'cp437'],
        codePageNumber: options?.codePageNumber ?? -1,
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
      const paper = resolvePaper(options?.paper);
      return new Uint8Array(
        getNative().hr(codePoint, paper.dotsPerLine, paper.charsPerLine)
      );
    } catch (err) {
      throw toEscposError(err);
    }
  },

  row(left: string, right: string, options?: RowOptions): Uint8Array {
    try {
      const paper = resolvePaper(options?.paper);
      const buf = getNative().row(left, right, {
        dotsPerLine: paper.dotsPerLine,
        charsPerLine: paper.charsPerLine,
        bold: options?.bold ?? false,
        underline: mapUnderline(options?.underline),
        invert: options?.invert ?? false,
        font: FONT_MAP[options?.font ?? 'A'],
        encoding: ENCODING_MAP[options?.encoding ?? 'cp437'],
        codePageNumber: options?.codePageNumber ?? -1,
        gap: options?.gap ?? 1,
      });
      return new Uint8Array(buf);
    } catch (err) {
      throw toEscposError(err);
    }
  },

  table(spec: TableSpec): Uint8Array {
    try {
      const paper = resolvePaper(spec.paper);
      const payload = JSON.stringify({
        columns: spec.columns,
        rows: spec.rows,
        dotsPerLine: paper.dotsPerLine,
        charsPerLine: paper.charsPerLine,
        separator: spec.separator === false ? null : (spec.separator ?? '-'),
        columnGap: spec.columnGap ?? 1,
        headerBold: spec.headerBold ?? true,
        encoding: spec.encoding ?? 'cp437',
        codePageNumber: spec.codePageNumber ?? null,
      });
      return new Uint8Array(getNative().tableJson(payload));
    } catch (err) {
      throw toEscposError(err);
    }
  },

  qr(data: string, options?: QrOptions): Uint8Array {
    try {
      const buf = getNative().qr(data, {
        size: options?.size ?? 6,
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
      const buf = getNative().barcode(data, {
        format: BARCODE_FORMAT_MAP[options?.format ?? 'code128'],
        width: options?.width ?? 2,
        height: options?.height ?? 64,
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
      const mode = options?.mode === 'full' ? 0 : 1;
      const feedLines = options?.feedLines ?? 3;
      return new Uint8Array(getNative().cut(mode, feedLines));
    } catch (err) {
      throw toEscposError(err);
    }
  },

  drawer(options?: DrawerOptions): Uint8Array {
    try {
      return new Uint8Array(
        getNative().drawer(
          options?.pin ?? 0,
          options?.onMs ?? 100,
          options?.offMs ?? 200
        )
      );
    } catch (err) {
      throw toEscposError(err);
    }
  },

  beep(count = 1, durationUnits = 2): Uint8Array {
    try {
      return new Uint8Array(getNative().beep(count, durationUnits));
    } catch (err) {
      throw toEscposError(err);
    }
  },

  selfTest(): Uint8Array {
    try {
      return new Uint8Array(getNative().selfTest());
    } catch (err) {
      throw toEscposError(err);
    }
  },

  status(request: StatusRequest = 'paperRoll'): Uint8Array {
    try {
      return new Uint8Array(getNative().status(STATUS_MAP[request]));
    } catch (err) {
      throw toEscposError(err);
    }
  },

  raw(bytes: Uint8Array): Uint8Array {
    return bytes;
  },

  concat: concatBytes,

  /**
   * Synchronously encodes a pre-decoded `RasterImage` (from `prepareImage()`) into ESC/POS raster bytes.
   */
  encodeRaster(raster: RasterImage, options?: ImageOptions): Uint8Array {
    try {
      const cut = mapCut(options?.cut);
      const buf = getNative().encodeRaster(
        toArrayBuffer(raster.data),
        raster.widthDots,
        raster.heightDots,
        raster.widthBytes,
        ALIGN_MAP[options?.align ?? 'center'],
        options?.maxBandHeight ?? 256,
        cut.mode,
        cut.feedLines
      );
      return new Uint8Array(buf);
    } catch (err) {
      throw toEscposError(err);
    }
  },

  /**
   * Decodes, resizes, and dithers a PNG/JPEG image once into a reusable `RasterImage`.
   */
  async prepareImage(
    source: Uint8Array | string,
    options?: ImageOptions
  ): Promise<RasterImage> {
    try {
      const nativeOpts = toNativeImageOptions(options);
      const res =
        typeof source === 'string'
          ? await getNative().prepareImageBase64(source, nativeOpts)
          : await getNative().prepareImageBytes(
              toArrayBuffer(source),
              nativeOpts
            );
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
   * Encodes a PNG/JPEG (`Uint8Array` or base64 `string`) or cached `RasterImage` into ESC/POS raster bytes.
   */
  async image(
    source: ImageSource,
    options?: ImageOptions
  ): Promise<Uint8Array> {
    if (source instanceof RasterImage) {
      return Escpos.encodeRaster(source, options);
    }
    try {
      const nativeOpts = toNativeImageOptions(options);
      const buf =
        typeof source === 'string'
          ? await getNative().encodeImageBase64(source, nativeOpts)
          : await getNative().encodeImageBytes(
              toArrayBuffer(source),
              nativeOpts
            );
      return new Uint8Array(buf);
    } catch (err) {
      throw toEscposError(err, 'INVALID_IMAGE');
    }
  },

  /**
   * Renders arbitrary Unicode text (Japanese, Chinese, Korean, Hindi, Arabic, Thai, Emoji)
   * into a reusable `RasterImage` using Android's native text layout engine.
   */
  async prepareText(
    content: string,
    options?: RasterTextOptions
  ): Promise<RasterImage> {
    try {
      const paper = resolvePaper(options?.paper);
      const widthDots = options?.width ?? paper.dotsPerLine;
      const res = await getTextRenderer().renderText(content, {
        widthDots,
        fontSize: options?.fontSize ?? 24,
        bold: options?.bold ?? false,
        underline: mapUnderline(options?.underline) > 0,
        invert: options?.invert ?? false,
        align: ALIGN_MAP[options?.align ?? 'left'],
        lineSpacing: options?.lineSpacing ?? 1.15,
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
   * Renders arbitrary Unicode text directly to ESC/POS `GS v 0` raster bytes.
   * Works on any thermal printer regardless of firmware font ROM.
   */
  async rasterText(
    content: string,
    options?: RasterTextOptions
  ): Promise<Uint8Array> {
    const raster = await Escpos.prepareText(content, options);
    return Escpos.encodeRaster(raster, {
      align: 'left', // Alignment is already rendered inside the full-width bitmap
      maxBandHeight: options?.maxBandHeight ?? 256,
      cut: options?.cut,
    });
  },

  /**
   * Creates a fluent `ReceiptBuilder` supporting `.group()`, `.each()`, `.if()`, and lazy `.image()`.
   */
  receipt(options?: ReceiptOptions): ReceiptBuilder {
    return new ReceiptBuilder(options);
  },
};

export * from './types';
export {
  ReceiptBuilder,
  type ReceiptOptions,
  type ReceiptStyleDefaults,
} from './receipt';
