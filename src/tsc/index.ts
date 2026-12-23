import { Platform } from 'react-native';
import { NitroModules } from 'react-native-nitro-modules';
import { EscposError, toEscposError } from '../errors';
import type { Encoding, QrLevel } from '../escpos/types';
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
  if (Platform.OS !== 'android') {
    throw new EscposError(
      'UNSUPPORTED_PLATFORM',
      `@vioku/react-native-escpos only supports Android (current platform: ${Platform.OS})`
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

export const Tsc = {
  async label(spec: LabelSpec): Promise<Uint8Array> {
    try {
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
