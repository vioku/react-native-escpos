import type { HybridObject } from 'react-native-nitro-modules';

export interface NativePrinterDevice {
  name: string;
  address: string;
  bonded: boolean;
  connected: boolean;
}

export interface NativeConnectOptions {
  timeoutMs: number;
  insecure: boolean;
  autoRetry: boolean;
}

export interface NativeWriteOptions {
  chunkSize: number;
  delayMs: number;
}

export interface BluetoothManager extends HybridObject<{
  android: 'kotlin';
}> {
  isSupported(): boolean;
  isEnabled(): Promise<boolean>;
  requestEnable(): Promise<boolean>;
  hasPermissions(): boolean;
  requestPermissions(): Promise<boolean>;
  getPairedDevices(): Promise<NativePrinterDevice[]>;
  startDiscovery(): Promise<void>;
  stopDiscovery(): Promise<void>;
  connect(
    address: string,
    options: NativeConnectOptions
  ): Promise<NativePrinterDevice>;
  disconnect(): Promise<void>;
  unpair(address: string): Promise<void>;
  getConnectedDevice(): Promise<NativePrinterDevice | null>;
  write(data: ArrayBuffer, options: NativeWriteOptions): Promise<number>;
  read(timeoutMs: number): Promise<ArrayBuffer>;

  onDeviceFound(callback: (device: NativePrinterDevice) => void): () => void;
  onDiscoveryFinished(callback: () => void): () => void;
  onConnected(callback: (device: NativePrinterDevice) => void): () => void;
  onDisconnected(callback: (address: string) => void): () => void;
  onConnectionFailed(
    callback: (address: string, reason: string) => void
  ): () => void;
  onBluetoothStateChanged(callback: (enabled: boolean) => void): () => void;
}
