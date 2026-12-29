export type Align = 'left' | 'center' | 'right';
export type Font = 'A' | 'B';
export type Underline = 'none' | 'single' | 'double' | boolean;
export type RasterUnderline = 'none' | 'single' | boolean;
export type TextScale = 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8;
export type TextSize = TextScale | [TextScale, TextScale];
export type Encoding =
  'cp437' | 'cp850' | 'cp1252' | 'gbk' | 'shift_jis' | 'utf8' | 'auto';

export type PaperConfig =
  | 58
  | 80
  | {
      widthMm?: number;
      dotsPerLine?: number;
      charsPerLine?: number;
    };

export type TextRenderMode = 'native' | 'raster';

export interface TextOptions {
  align?: Align;
  bold?: boolean;
  underline?: Underline;
  invert?: boolean;
  rotate?: boolean;
  font?: Font;
  size?: TextSize;
  encoding?: Encoding;
  codePageNumber?: number;
  wrap?: number | boolean;
  newline?: boolean;
  paper?: PaperConfig;
}

export interface ReceiptNativeTextOptions extends TextOptions {
  /** Fast printer ROM text commands (default). */
  mode?: 'native';
  fontSize?: never;
  lineSpacing?: never;
  width?: never;
}

export interface ReceiptRasterTextOptions extends Omit<
  RasterTextOptions,
  'cut' | 'maxBandHeight'
> {
  /**
   * Renders via native OS text layout (Android StaticLayout / iOS CoreText;
   * supports Japanese, Chinese, Korean, Hindi, Arabic, Thai, and Color Emoji on any printer).
   */
  mode: 'raster';
  rotate?: never;
  font?: never;
  size?: never;
  encoding?: never;
  codePageNumber?: never;
  wrap?: never;
  newline?: never;
}

export type ReceiptTextOptions =
  ReceiptNativeTextOptions | ReceiptRasterTextOptions;

export interface RasterTextOptions {
  paper?: PaperConfig;
  /** Raster width in dots (`8`–`2048`, default: `paper.dotsPerLine`). */
  width?: number;
  align?: Align;
  bold?: boolean;
  underline?: RasterUnderline;
  invert?: boolean;
  /** Font size in pixels (`8`–`160`, default: `24`). */
  fontSize?: number;
  /** Line spacing multiplier (`0.8`–`3.0`, default: `1.15`). */
  lineSpacing?: number;
  /** Maximum dots per `GS v 0` raster band (default: `256`). */
  maxBandHeight?: number;
  cut?: boolean | CutOptions;
}

export interface RowOptions {
  paper?: PaperConfig;
  bold?: boolean;
  underline?: Underline;
  invert?: boolean;
  font?: Font;
  encoding?: Encoding;
  codePageNumber?: number;
  gap?: number;
}

export interface TableColumn {
  width?: number;
  align?: Align;
  header?: string;
}

export interface TableSpec {
  columns: TableColumn[];
  rows: string[][];
  paper?: PaperConfig;
  separator?: string | false;
  columnGap?: number;
  headerBold?: boolean;
  encoding?: Encoding;
  codePageNumber?: number;
}

export type QrLevel = 'L' | 'M' | 'Q' | 'H';
export type QrMode = 'native' | 'raster';

export interface QrOptions {
  size?: number;
  level?: QrLevel;
  align?: Align;
  mode?: QrMode;
}

export type BarcodeFormat =
  | 'upc-a'
  | 'upc-e'
  | 'ean13'
  | 'ean8'
  | 'code39'
  | 'itf'
  | 'codabar'
  | 'code93'
  | 'code128';

export type HriPosition = 'none' | 'above' | 'below' | 'both';

export interface BarcodeOptions {
  format?: BarcodeFormat;
  width?: number;
  height?: number;
  hriPosition?: HriPosition;
  hriFont?: Font;
  align?: Align;
}

export type DitherMode = 'threshold' | 'floyd-steinberg' | 'atkinson';
export type AlphaBackground = 'white' | 'black';

export interface CutOptions {
  mode?: 'full' | 'partial';
  feedLines?: number;
}

export interface DrawerOptions {
  pin?: 0 | 1;
  onMs?: number;
  offMs?: number;
}

export type StatusRequest = 'printer' | 'offline' | 'error' | 'paperRoll';

export interface ImageOptions {
  width?: number;
  align?: Align;
  dither?: DitherMode;
  threshold?: number;
  paper?: PaperConfig;
  maxBandHeight?: number;
  background?: AlphaBackground;
  cut?: boolean | CutOptions;
}

/**
 * Pre-decoded, resized, and dithered 1-bit monochrome bitmap returned by `Escpos.prepareImage()`.
 * Can be reused across receipts with zero decode/dither cost and works with `buildSync()`.
 */
export class RasterImage {
  readonly widthDots: number;
  readonly heightDots: number;
  readonly widthBytes: number;
  readonly data: Uint8Array;

  constructor(
    widthDots: number,
    heightDots: number,
    widthBytes: number,
    data: Uint8Array
  ) {
    this.widthDots = widthDots;
    this.heightDots = heightDots;
    this.widthBytes = widthBytes;
    this.data = data;
  }
}

export type ImageSource = Uint8Array | string | RasterImage;

export interface ResolvedPaper {
  dotsPerLine: number;
  charsPerLine: number;
}

export function resolvePaper(paper: PaperConfig = 58): ResolvedPaper {
  if (paper === 58) {
    return { dotsPerLine: 384, charsPerLine: 32 };
  }
  if (paper === 80) {
    return { dotsPerLine: 576, charsPerLine: 48 };
  }
  const base =
    paper.widthMm !== undefined && paper.widthMm >= 72
      ? { dotsPerLine: 576, charsPerLine: 48 }
      : { dotsPerLine: 384, charsPerLine: 32 };
  return {
    dotsPerLine: paper.dotsPerLine ?? base.dotsPerLine,
    charsPerLine: paper.charsPerLine ?? base.charsPerLine,
  };
}
