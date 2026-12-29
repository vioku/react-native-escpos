import { Platform } from 'react-native';
import { NitroModules } from 'react-native-nitro-modules';
import { EscposError, toEscposError } from '../errors';
import type { Encoding, QrLevel } from '../escpos/types';
import { assertIntInRange } from '../escpos/validation';
import type { TscEncoder as NativeTscEncoder } from './TscEncoder.nitro';

export type TscRotation = 0 | 90 | 180 | 270;
export type TscBitmapMode = 'overwrite' | 'or' | 'xor';

export interface LabelPaper {
  widthMm: number;
  heightMm: number;
  gapMm?: number;
  gapOffsetMm?: number;
}

export type LabelElement =
  | {
      type: 'text';
      text: string;
      x: number;
      y: number;
      font?: string;
      rotate?: TscRotation;
      xScale?: number;
      yScale?: number;
    }
  | {
      type: 'qr';
      data: string;
      x: number;
      y: number;
      cellWidth?: number;
      level?: QrLevel;
      rotate?: TscRotation;
    }
  | {
      type: 'barcode';
      data: string;
      x: number;
      y: number;
      format: string;
      height?: number;
      readable?: boolean;
      rotate?: TscRotation;
      narrow?: number;
      wide?: number;
    }
  | {
      type: 'image';
      source: Uint8Array | string;
      x: number;
      y: number;
      width: number;
      mode?: TscBitmapMode;
    }
  | {
      type: 'box';
      x: number;
      y: number;
      x2: number;
      y2: number;
      thickness?: number;
    }
  | {
      type: 'bar';
      x: number;
      y: number;
      width: number;
      height: number;
    }
  | {
      type: 'erase';
      x: number;
      y: number;
      width: number;
      height: number;
    }
  | {
      type: 'reverse';
      x: number;
      y: number;
      width: number;
      height: number;
    };

export interface LabelSpec {
  paper: LabelPaper;
  density?: number;
  speed?: number;
  direction?: 0 | 1;
  reference?: [number, number];
  tear?: boolean;
  peel?: boolean;
  cutter?: boolean;
  sound?: [number, number];
  copies?: number;
  encoding?: Encoding;
  elements: LabelElement[];
}

let cachedNative: NativeTscEncoder | null = null;

function getNative(): NativeTscEncoder {
  if (Platform.OS !== 'android' && Platform.OS !== 'ios') {
    throw new EscposError(
      'UNSUPPORTED_PLATFORM',
      `@vioku/react-native-escpos TSC encoder only supports Android and iOS (current platform: ${Platform.OS})`
    );
  }
  if (!cachedNative) {
    cachedNative =
      NitroModules.createHybridObject<NativeTscEncoder>('TscEncoder');
  }
  return cachedNative;
}

/** @internal Reset or inject native TSC encoder (for unit tests). */
export function __setTscNativeForTests(mock: NativeTscEncoder | null): void {
  cachedNative = mock;
}

const B64_CHARS =
  'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

/* eslint-disable no-bitwise */
function bytesToBase64(bytes: Uint8Array): string {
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
/* eslint-enable no-bitwise */

function validateLabelSpec(spec: LabelSpec): void {
  assertIntInRange(spec.paper.widthMm, 1, 65535, 'paper.widthMm');
  assertIntInRange(spec.paper.heightMm, 1, 65535, 'paper.heightMm');
  if (spec.paper.gapMm !== undefined) {
    assertIntInRange(spec.paper.gapMm, 0, 65535, 'paper.gapMm');
  }
  if (spec.paper.gapOffsetMm !== undefined) {
    assertIntInRange(spec.paper.gapOffsetMm, 0, 65535, 'paper.gapOffsetMm');
  }
  if (spec.density !== undefined) {
    assertIntInRange(spec.density, 0, 15, 'density');
  }
  if (spec.speed !== undefined) {
    assertIntInRange(spec.speed, 1, 255, 'speed');
  }
  if (spec.copies !== undefined) {
    assertIntInRange(spec.copies, 1, 65535, 'copies');
  }
  if (spec.reference !== undefined) {
    assertIntInRange(spec.reference[0], 0, 65535, 'reference[0]');
    assertIntInRange(spec.reference[1], 0, 65535, 'reference[1]');
  }
  if (spec.sound !== undefined) {
    assertIntInRange(spec.sound[0], 0, 9, 'sound[0]');
    assertIntInRange(spec.sound[1], 1, 65535, 'sound[1]');
  }

  for (let i = 0; i < spec.elements.length; i += 1) {
    const elem = spec.elements[i]!;
    assertIntInRange(elem.x, 0, 65535, `elements[${i}].x`);
    assertIntInRange(elem.y, 0, 65535, `elements[${i}].y`);
    switch (elem.type) {
      case 'text':
        if (elem.xScale !== undefined) {
          assertIntInRange(elem.xScale, 1, 10, `elements[${i}].xScale`);
        }
        if (elem.yScale !== undefined) {
          assertIntInRange(elem.yScale, 1, 10, `elements[${i}].yScale`);
        }
        break;
      case 'qr':
        if (elem.cellWidth !== undefined) {
          assertIntInRange(elem.cellWidth, 1, 10, `elements[${i}].cellWidth`);
        }
        break;
      case 'barcode':
        if (elem.height !== undefined) {
          assertIntInRange(elem.height, 1, 65535, `elements[${i}].height`);
        }
        if (elem.narrow !== undefined) {
          assertIntInRange(elem.narrow, 1, 255, `elements[${i}].narrow`);
        }
        if (elem.wide !== undefined) {
          assertIntInRange(elem.wide, 1, 255, `elements[${i}].wide`);
        }
        break;
      case 'image':
        assertIntInRange(elem.width, 1, 65535, `elements[${i}].width`);
        break;
      case 'box':
        assertIntInRange(elem.x2, 0, 65535, `elements[${i}].x2`);
        assertIntInRange(elem.y2, 0, 65535, `elements[${i}].y2`);
        if (elem.thickness !== undefined) {
          assertIntInRange(
            elem.thickness,
            1,
            65535,
            `elements[${i}].thickness`
          );
        }
        break;
      case 'bar':
      case 'erase':
      case 'reverse':
        assertIntInRange(elem.width, 1, 65535, `elements[${i}].width`);
        assertIntInRange(elem.height, 1, 65535, `elements[${i}].height`);
        break;
    }
  }
}

export const Tsc = {
  async label(spec: LabelSpec): Promise<Uint8Array> {
    try {
      validateLabelSpec(spec);
      const normalized = {
        ...spec,
        elements: spec.elements.map((elem) => {
          if (elem.type !== 'image') {
            return elem;
          }
          return {
            type: 'image' as const,
            base64:
              typeof elem.source === 'string'
                ? elem.source
                : bytesToBase64(elem.source),
            x: elem.x,
            y: elem.y,
            width: elem.width,
            mode: elem.mode ?? 'overwrite',
          };
        }),
      };
      const buf = await getNative().encodeLabelJson(JSON.stringify(normalized));
      return new Uint8Array(buf);
    } catch (err) {
      throw toEscposError(err);
    }
  },
};
