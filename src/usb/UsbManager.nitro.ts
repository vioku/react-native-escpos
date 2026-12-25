import type { HybridObject } from 'react-native-nitro-modules';
import type { NativeWriteOptions } from '../bluetooth/BluetoothManager.nitro';

export interface NativeUsbDevice {
  /** Unique Android USB bus path (`device.deviceName`, e.g. `"/dev/bus/usb/001/002"`). */
  id: string;
  /** Ephemeral integer OS device ID for the current plug session. */
  deviceId: number;
  vendorId: number;
  productId: number;
  productName: string;
  manufacturerName: string;
  /** Populated only when USB permission is granted (Android 10+ restricts serialNumber beforehand). */
  serialNumber: string;
  /** `true` if the device or any interface advertises USB Printer Class (`0x07`). */
  isPrinterClass: boolean;
  hasPermission: boolean;
  connected: boolean;
}

export interface NativeUsbConnectOptions {
  /** Automatically request Android USB permission if not yet granted (default: `true`). */
  autoRequestPermission: boolean;
  /** Permission prompt timeout in milliseconds (`0` = default `30_000`). */
  permissionTimeoutMs: number;
  /** Bulk transfer write timeout per chunk in milliseconds (`0` = default `5_000`). */
  timeoutMs: number;
  /** Explicit USB interface index (`-1` = auto-discover Printer Class -> bulk OUT). */
  interfaceIndex: number;
  /** Force claim interface (`claimInterface(iface, force)`) to detach kernel driver if needed (default: `true`). */
  forceClaim: boolean;
}

export interface UsbManager extends HybridObject<{
  android: 'kotlin';
}> {
  isSupported(): boolean;
  getDevices(onlyPrinters: boolean): Promise<NativeUsbDevice[]>;
  hasPermission(deviceId: string): boolean;
  requestPermission(deviceId: string, timeoutMs: number): Promise<boolean>;

  connect(
    deviceId: string,
    options: NativeUsbConnectOptions
  ): Promise<NativeUsbDevice>;
  disconnect(deviceId: string): Promise<void>;
  getConnectedDevices(): Promise<NativeUsbDevice[]>;

  write(
    deviceId: string,
    data: ArrayBuffer,
    options: NativeWriteOptions
  ): Promise<number>;
  read(deviceId: string, timeoutMs: number): Promise<ArrayBuffer>;

  onDeviceAttached(callback: (device: NativeUsbDevice) => void): () => void;
  onDeviceDetached(
    callback: (id: string, vendorId: number, productId: number) => void
  ): () => void;
  onConnected(callback: (device: NativeUsbDevice) => void): () => void;
  onDisconnected(callback: (id: string) => void): () => void;
  onConnectionFailed(
    callback: (id: string, reason: string) => void
  ): () => void;
}
