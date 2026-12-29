import type { HybridObject } from 'react-native-nitro-modules';

export interface NativeTextOptions {
  align: number;
  bold: boolean;
  underline: number;
  invert: boolean;
  rotate: boolean;
  font: number;
  sizeWidth: number;
  sizeHeight: number;
  encoding: number;
  codePageNumber: number;
  wrapWidth: number;
  newline: boolean;
}

export interface NativeRowOptions {
  dotsPerLine: number;
  charsPerLine: number;
  bold: boolean;
  underline: number;
  invert: boolean;
  font: number;
  encoding: number;
  codePageNumber: number;
  gap: number;
}

export interface NativeQrOptions {
  size: number;
  level: number;
  align: number;
  mode: number;
}

export interface NativeBarcodeOptions {
  format: number;
  width: number;
  height: number;
  hriPosition: number;
  hriFont: number;
  align: number;
}

export interface NativeImageOptions {
  width: number;
  dotsPerLine: number;
  charsPerLine: number;
  align: number;
  dither: number;
  threshold: number;
  maxBandHeight: number;
  background: number;
  cutMode: number;
  cutFeedLines: number;
}

export interface NativePreparedRaster {
  widthDots: number;
  heightDots: number;
  widthBytes: number;
  data: ArrayBuffer;
}

export interface EscposEncoder extends HybridObject<{
  ios: 'c++';
  android: 'c++';
}> {
  readonly version: string;

  init(): ArrayBuffer;
  feedLines(lines: number): ArrayBuffer;
  feedDots(dots: number): ArrayBuffer;
  cut(mode: number, feedLines: number): ArrayBuffer;
  drawer(pin: number, onMs: number, offMs: number): ArrayBuffer;
  beep(count: number, durationUnits: number): ArrayBuffer;
  selfTest(): ArrayBuffer;
  status(request: number): ArrayBuffer;
  hr(charCode: number, dotsPerLine: number, charsPerLine: number): ArrayBuffer;

  text(content: string, options: NativeTextOptions): ArrayBuffer;
  row(left: string, right: string, options: NativeRowOptions): ArrayBuffer;
  tableJson(json: string): ArrayBuffer;
  qr(data: string, options: NativeQrOptions): ArrayBuffer;
  barcode(data: string, options: NativeBarcodeOptions): ArrayBuffer;

  encodeRaster(
    data: ArrayBuffer,
    widthDots: number,
    heightDots: number,
    widthBytes: number,
    align: number,
    maxBandHeight: number,
    cutMode: number,
    cutFeedLines: number
  ): ArrayBuffer;

  prepareImageBytes(
    bytes: ArrayBuffer,
    options: NativeImageOptions
  ): Promise<NativePreparedRaster>;
  prepareImageBase64(
    base64: string,
    options: NativeImageOptions
  ): Promise<NativePreparedRaster>;
  encodeImageBytes(
    bytes: ArrayBuffer,
    options: NativeImageOptions
  ): Promise<ArrayBuffer>;
  encodeImageBase64(
    base64: string,
    options: NativeImageOptions
  ): Promise<ArrayBuffer>;
}
