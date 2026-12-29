import type { HybridObject } from 'react-native-nitro-modules';
import type { NativeWriteOptions } from '../bluetooth/BluetoothManager.nitro';

export interface NativeBleDevice {
  name: string;
  address: string;
  rssi: number;
  connected: boolean;
}

export interface NativeBleScanOptions {
  /** Optional scan timeout in milliseconds (`0` = scan until `stopScan()`). */
  timeoutMs: number;
  /** Optional GATT service UUID filter (empty array = scan all nearby BLE devices). */
  serviceUuids: string[];
}

export interface NativeBleConnectOptions {
  /** Connection + service discovery timeout in milliseconds (default: 10_000). */
  timeoutMs: number;
  /** Optional explicit GATT service UUID (empty string = auto-discover). */
  serviceUuid: string;
  /** Optional explicit write characteristic UUID (empty string = auto-discover). */
  writeCharacteristicUuid: string;
  /** Optional explicit notify/read characteristic UUID (empty string = auto-discover). */
  notifyCharacteristicUuid: string;
  /** Requested ATT MTU size (default: 512; `0` = skip MTU negotiation). */
  mtu: number;
  /** Automatically retry once on Android GATT status 133 error (default: true). */
  autoRetry: boolean;
}

export interface BleManager extends HybridObject<{
  ios: 'swift';
  android: 'kotlin';
}> {
  isSupported(): boolean;
  isEnabled(): Promise<boolean>;
  hasPermissions(): boolean;
  requestPermissions(): Promise<boolean>;

  startScan(options: NativeBleScanOptions): Promise<void>;
  stopScan(): Promise<void>;

  connect(
    address: string,
    options: NativeBleConnectOptions
  ): Promise<NativeBleDevice>;
  disconnect(): Promise<void>;
  getConnectedDevice(): Promise<NativeBleDevice | null>;
  getNegotiatedMtu(): number;

  write(data: ArrayBuffer, options: NativeWriteOptions): Promise<number>;
  read(timeoutMs: number): Promise<ArrayBuffer>;

  onDeviceFound(callback: (device: NativeBleDevice) => void): () => void;
  onScanFinished(callback: () => void): () => void;
  onScanFailed(callback: (code: number, reason: string) => void): () => void;
  onConnected(callback: (device: NativeBleDevice) => void): () => void;
  onDisconnected(callback: (address: string) => void): () => void;
  onConnectionFailed(
    callback: (address: string, reason: string) => void
  ): () => void;
  onBluetoothStateChanged(callback: (enabled: boolean) => void): () => void;
}
