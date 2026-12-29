import { Platform } from 'react-native';
import { NitroModules, type HybridObject } from 'react-native-nitro-modules';
import { EscposError } from './errors';

export type SupportedPlatform = 'android' | 'ios';

export interface NativeAccessor<T> {
  get(): T;
  setForTests(mock: T | null): void;
}

/**
 * Creates a lazily-cached Nitro HybridObject accessor with consistent platform guards
 * and test-mock injection across all encoder and transport modules.
 */
export function createHybridAccessor<
  T extends HybridObject<{
    ios?: 'swift' | 'c++';
    android?: 'kotlin' | 'c++';
  }>,
>(
  hybridName: string,
  label: string,
  platforms: readonly SupportedPlatform[] = ['android', 'ios']
): NativeAccessor<T> {
  let cached: T | null = null;
  return {
    get(): T {
      if (!platforms.includes(Platform.OS as SupportedPlatform)) {
        const supported =
          platforms.length === 1 && platforms[0] === 'android'
            ? 'Android'
            : 'Android and iOS';
        throw new EscposError(
          'UNSUPPORTED_PLATFORM',
          `@vioku/react-native-escpos ${label} only supports ${supported} (current platform: ${Platform.OS})`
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
