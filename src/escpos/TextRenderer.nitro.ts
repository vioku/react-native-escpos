import type { HybridObject } from 'react-native-nitro-modules';

export interface NativeRasterTextOptions {
  widthDots: number;
  fontSize: number;
  bold: boolean;
  underline: boolean;
  invert: boolean;
  align: number; // 0 = left, 1 = center, 2 = right
  lineSpacing: number;
}

export interface NativeRenderedTextRaster {
  widthDots: number;
  heightDots: number;
  widthBytes: number;
  data: ArrayBuffer;
}

export interface TextRenderer extends HybridObject<{
  ios: 'swift';
  android: 'kotlin';
}> {
  renderText(
    text: string,
    options: NativeRasterTextOptions
  ): Promise<NativeRenderedTextRaster>;
}
