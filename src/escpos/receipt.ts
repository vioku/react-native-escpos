import { EscposError } from '../errors';
import { concatBytes } from '../transport';
import { EscposCore as Escpos } from './encoder';
import {
  RasterImage,
  type Align,
  type BarcodeOptions,
  type CutOptions,
  type DrawerOptions,
  type Encoding,
  type Font,
  type ImageOptions,
  type ImageSource,
  type PaperConfig,
  type QrOptions,
  type RasterUnderline,
  type ReceiptTextOptions,
  type RowOptions,
  type TableSpec,
  type TextOptions,
  type TextRenderMode,
  type TextSize,
  type Underline,
} from './types';

export interface ReceiptStyleDefaults {
  align?: Align;
  bold?: boolean;
  underline?: Underline;
  invert?: boolean;
  rotate?: boolean;
  font?: Font;
  size?: TextSize;
  encoding?: Encoding;
  codePageNumber?: number;
  mode?: TextRenderMode;
  width?: number;
  fontSize?: number;
  lineSpacing?: number;
}

export interface ReceiptOptions extends ReceiptStyleDefaults {
  /** Paper size preset (`58` | `80`) or custom dimensions (default: `58`). */
  paper?: PaperConfig;
  /** Prepend `ESC @` printer init command automatically (default: `true`). */
  init?: boolean;
}

type Op =
  | { kind: 'sync'; run: () => Uint8Array }
  | { kind: 'async'; run: () => Promise<Uint8Array> };

/**
 * Fluent, scoped receipt builder.
 *
 * Conventions:
 * - Callback combinators (`.group()`, `.each()`, `.if()`) always receive the builder `r` as the first parameter.
 * - Callbacks return `void` (no need to `return r`).
 * - `.image()` is lazy: `RasterImage` stays synchronous (`buildSync()` works), while raw PNG/JPEG/base64 runs asynchronously in `.build()`.
 */
export class ReceiptBuilder {
  private readonly paper: PaperConfig;
  private readonly ops: Op[] = [];
  private readonly styleStack: ReceiptStyleDefaults[];

  constructor(options?: ReceiptOptions) {
    this.paper = options?.paper ?? 58;
    this.styleStack = [
      {
        align: options?.align,
        bold: options?.bold,
        underline: options?.underline,
        invert: options?.invert,
        rotate: options?.rotate,
        font: options?.font,
        size: options?.size,
        encoding: options?.encoding,
        codePageNumber: options?.codePageNumber,
        mode: options?.mode,
        fontSize: options?.fontSize,
        lineSpacing: options?.lineSpacing,
        width: options?.width,
      },
    ];

    if (options?.init ?? true) {
      this.ops.push({ kind: 'sync', run: () => Escpos.init() });
    }
  }

  private currentStyle(): ReceiptStyleDefaults {
    return this.styleStack[this.styleStack.length - 1] ?? {};
  }

  /**
   * Groups commands for readability, optional scoped style defaults, or reusable sub-templates.
   */
  group(fn: (r: ReceiptBuilder) => void): this;
  group(style: ReceiptStyleDefaults, fn: (r: ReceiptBuilder) => void): this;
  group(
    styleOrFn: ReceiptStyleDefaults | ((r: ReceiptBuilder) => void),
    maybeFn?: (r: ReceiptBuilder) => void
  ): this {
    if (typeof styleOrFn === 'function') {
      styleOrFn(this);
      return this;
    }

    const merged: ReceiptStyleDefaults = {
      ...this.currentStyle(),
      ...styleOrFn,
    };
    this.styleStack.push(merged);
    try {
      maybeFn?.(this);
    } finally {
      this.styleStack.pop();
    }
    return this;
  }

  /**
   * Iterates over `items`, passing `(r, item, index)` into `fn`.
   */
  each<T>(
    items: readonly T[],
    fn: (r: ReceiptBuilder, item: T, index: number) => void
  ): this {
    for (let i = 0; i < items.length; i += 1) {
      fn(this, items[i] as T, i);
    }
    return this;
  }

  /**
   * Conditionally executes `thenFn` (with narrowed non-null value) or optional `elseFn`.
   */
  if<T>(
    condition: T | null | undefined | false,
    thenFn: (r: ReceiptBuilder, value: NonNullable<T>) => void,
    elseFn?: (r: ReceiptBuilder) => void
  ): this {
    if (condition) {
      thenFn(this, condition as NonNullable<T>);
    } else if (elseFn) {
      elseFn(this);
    }
    return this;
  }

  text(content: string, options?: ReceiptTextOptions): this {
    const scope = this.currentStyle();
    const effectiveMode = options?.mode ?? scope.mode ?? 'native';

    if (effectiveMode === 'raster') {
      if (options && options.mode === 'raster') {
        const raw = options as unknown as Record<string, unknown>;
        for (const unsupported of [
          'size',
          'rotate',
          'font',
          'encoding',
          'codePageNumber',
          'wrap',
          'newline',
        ]) {
          if (raw[unsupported] !== undefined) {
            throw new EscposError(
              'INVALID_ARGUMENT',
              `Option "${unsupported}" is not supported when mode is "raster"`
            );
          }
        }
        if (raw.underline === 'double') {
          throw new EscposError(
            'INVALID_ARGUMENT',
            'Option "underline: \'double\'" is not supported when mode is "raster"'
          );
        }
      }

      const rawUnderline = options?.underline ?? scope.underline;
      const rasterUnderline: RasterUnderline | undefined =
        rawUnderline === 'double' ? 'single' : rawUnderline;
      const rasterWidth =
        options && 'width' in options && options.width !== undefined
          ? options.width
          : scope.width;
      const rasterFontSize =
        options && 'fontSize' in options && options.fontSize !== undefined
          ? options.fontSize
          : scope.fontSize;
      const rasterLineSpacing =
        options && 'lineSpacing' in options && options.lineSpacing !== undefined
          ? options.lineSpacing
          : scope.lineSpacing;

      const rasterOpts = {
        paper: options?.paper ?? this.paper,
        width: rasterWidth,
        align: options?.align ?? scope.align,
        bold: options?.bold ?? scope.bold,
        underline: rasterUnderline,
        invert: options?.invert ?? scope.invert,
        fontSize: rasterFontSize,
        lineSpacing: rasterLineSpacing,
      };
      this.ops.push({
        kind: 'async',
        run: () => Escpos.rasterText(content, rasterOpts),
      });
    } else {
      const nativeOpts: TextOptions = {
        align: scope.align,
        bold: scope.bold,
        underline: scope.underline,
        invert: scope.invert,
        rotate: scope.rotate,
        font: scope.font,
        size: scope.size,
        encoding: scope.encoding,
        codePageNumber: scope.codePageNumber,
        ...(options as TextOptions | undefined),
        paper: options?.paper ?? this.paper,
      };
      this.ops.push({
        kind: 'sync',
        run: () => Escpos.text(content, nativeOpts),
      });
    }
    return this;
  }

  hr(char = '-'): this {
    const paper = this.paper;
    this.ops.push({ kind: 'sync', run: () => Escpos.hr(char, { paper }) });
    return this;
  }

  row(left: string, right: string, options?: RowOptions): this {
    const scope = this.currentStyle();
    const merged: RowOptions = {
      bold: scope.bold,
      underline: scope.underline,
      invert: scope.invert,
      font: scope.font,
      encoding: scope.encoding,
      codePageNumber: scope.codePageNumber,
      ...options,
      paper: options?.paper ?? this.paper,
    };
    this.ops.push({
      kind: 'sync',
      run: () => Escpos.row(left, right, merged),
    });
    return this;
  }

  table(spec: TableSpec): this {
    const scope = this.currentStyle();
    const merged: TableSpec = {
      encoding: scope.encoding,
      codePageNumber: scope.codePageNumber,
      ...spec,
      paper: spec.paper ?? this.paper,
    };
    this.ops.push({ kind: 'sync', run: () => Escpos.table(merged) });
    return this;
  }

  qr(data: string, options?: QrOptions): this {
    const scope = this.currentStyle();
    const merged: QrOptions = {
      align: scope.align ?? 'center',
      ...options,
    };
    this.ops.push({ kind: 'sync', run: () => Escpos.qr(data, merged) });
    return this;
  }

  barcode(data: string, options?: BarcodeOptions): this {
    const scope = this.currentStyle();
    const merged: BarcodeOptions = {
      align: scope.align ?? 'center',
      ...options,
    };
    this.ops.push({ kind: 'sync', run: () => Escpos.barcode(data, merged) });
    return this;
  }

  image(source: ImageSource, options?: ImageOptions): this {
    const scope = this.currentStyle();
    const merged: ImageOptions = {
      align: scope.align ?? 'center',
      ...options,
      paper: options?.paper ?? this.paper,
    };

    if (source instanceof RasterImage) {
      this.ops.push({
        kind: 'sync',
        run: () => Escpos.encodeRaster(source, merged),
      });
    } else {
      this.ops.push({
        kind: 'async',
        run: () => Escpos.image(source, merged),
      });
    }
    return this;
  }

  feed(lines = 1): this {
    this.ops.push({ kind: 'sync', run: () => Escpos.feed(lines) });
    return this;
  }

  feedDots(dots: number): this {
    this.ops.push({ kind: 'sync', run: () => Escpos.feedDots(dots) });
    return this;
  }

  cut(options?: CutOptions): this {
    this.ops.push({ kind: 'sync', run: () => Escpos.cut(options) });
    return this;
  }

  drawer(options?: DrawerOptions): this {
    this.ops.push({ kind: 'sync', run: () => Escpos.drawer(options) });
    return this;
  }

  beep(count = 1, durationUnits = 2): this {
    this.ops.push({
      kind: 'sync',
      run: () => Escpos.beep(count, durationUnits),
    });
    return this;
  }

  raw(bytes: Uint8Array): this {
    this.ops.push({ kind: 'sync', run: () => bytes });
    return this;
  }

  /**
   * Builds the complete receipt into a single `Uint8Array`.
   * Executes queued async ops (raw images / `mode: 'raster'` text) sequentially
   * to keep peak memory usage low on constrained POS devices.
   */
  async build(): Promise<Uint8Array> {
    const parts: Uint8Array[] = [];
    for (const op of this.ops) {
      parts.push(op.kind === 'sync' ? op.run() : await op.run());
    }
    return concatBytes(parts);
  }

  /**
   * Synchronously builds the receipt into a single `Uint8Array`.
   * Throws `EscposError('ASYNC_REQUIRED')` if any un-prepared raw image was queued.
   */
  buildSync(): Uint8Array {
    const parts: Uint8Array[] = [];
    for (const op of this.ops) {
      if (op.kind === 'async') {
        throw new EscposError(
          'ASYNC_REQUIRED',
          'Receipt contains raw image(s) that require async decoding. Use `await receipt.build()` or pre-encode with `await Escpos.prepareImage()`.'
        );
      }
      parts.push(op.run());
    }
    return concatBytes(parts);
  }
}
