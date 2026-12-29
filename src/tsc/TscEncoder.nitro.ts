import type { HybridObject } from 'react-native-nitro-modules';

export interface TscEncoder extends HybridObject<{
  ios: 'c++';
  android: 'c++';
}> {
  encodeLabelJson(json: string): Promise<ArrayBuffer>;
}
