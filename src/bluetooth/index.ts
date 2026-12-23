import { Platform } from 'react-native';
import { NitroModules } from 'react-native-nitro-modules';
import { EscposError, toEscposError } from '../errors';
import {
  toArrayBuffer,
  type PrinterTransport,
  type WriteOptions,
} from '../transport';
import type {
  BluetoothManager as NativeBluetoothManager,
  NativePrinterDevice,
} from './BluetoothManager.nitro';

export type PrinterDevice = NativePrinterDevice;

export interface ConnectOptions {
  /** Connection timeout in milliseconds (default: 10_000). */
  timeoutMs?: number;
  /** Prefer insecure RFCOMM socket first (default: false). */
  insecure?: boolean;
  /** Automatically retry with opposite security mode on failure (default: true). */
  autoRetry?: boolean;
}

export interface BluetoothEventMap {
  deviceFound: PrinterDevice;
  discoveryFinished: void;
  connected: PrinterDevice;
  disconnected: { address: string };
  connectionFailed: { address: string; reason: string };
  bluetoothStateChanged: { enabled: boolean };
}

let cachedNative: NativeBluetoothManager | null = null;

function getNative(): NativeBluetoothManager {
  if (Platform.OS !== 'android') {
    throw new EscposError(
      'UNSUPPORTED_PLATFORM',
      `@vioku/react-native-escpos only supports Android (current platform: ${Platform.OS})`
    );
  }
  if (!cachedNative) {
    cachedNative =
      NitroModules.createHybridObject<NativeBluetoothManager>(
        'BluetoothManager'
      );
  }
  return cachedNative;
}

/** @internal Reset or inject cached native instance (for unit tests). */
export function __setBluetoothNativeForTests(
  mock: NativeBluetoothManager | null = null
): void {
  cachedNative = mock;
}

const DEFAULT_CONNECT: Required<ConnectOptions> = {
  timeoutMs: 10_000,
  insecure: false,
  autoRetry: true,
};

const DEFAULT_WRITE: Required<WriteOptions> = {
  chunkSize: 512,
  delayMs: 0,
};

export const Bluetooth = {
  isSupported(): boolean {
    if (Platform.OS !== 'android') {
      return false;
    }
    try {
      return getNative().isSupported();
    } catch {
      return false;
    }
  },

  async isEnabled(): Promise<boolean> {
    try {
      return await getNative().isEnabled();
    } catch (err) {
      throw toEscposError(err);
    }
  },

  async requestEnable(): Promise<boolean> {
    try {
      return await getNative().requestEnable();
    } catch (err) {
      throw toEscposError(err);
    }
  },

  hasPermissions(): boolean {
    if (Platform.OS !== 'android') {
      return false;
    }
    try {
      return getNative().hasPermissions();
    } catch {
      return false;
    }
  },

  async requestPermissions(): Promise<boolean> {
    try {
      return await getNative().requestPermissions();
    } catch (err) {
      throw toEscposError(err, 'PERMISSION_DENIED');
    }
  },

  async getPairedDevices(): Promise<PrinterDevice[]> {
    try {
      return await getNative().getPairedDevices();
    } catch (err) {
      throw toEscposError(err);
    }
  },

  async startDiscovery(): Promise<void> {
    try {
      await getNative().startDiscovery();
    } catch (err) {
      throw toEscposError(err);
    }
  },

  async stopDiscovery(): Promise<void> {
    try {
      await getNative().stopDiscovery();
    } catch (err) {
      throw toEscposError(err);
    }
  },

  async connect(
    address: string,
    options?: ConnectOptions
  ): Promise<PrinterDevice> {
    try {
      return await getNative().connect(address, {
        timeoutMs: options?.timeoutMs ?? DEFAULT_CONNECT.timeoutMs,
        insecure: options?.insecure ?? DEFAULT_CONNECT.insecure,
        autoRetry: options?.autoRetry ?? DEFAULT_CONNECT.autoRetry,
      });
    } catch (err) {
      throw toEscposError(err, 'CONNECTION_FAILED');
    }
  },

  async disconnect(): Promise<void> {
    try {
      await getNative().disconnect();
    } catch (err) {
      throw toEscposError(err);
    }
  },

  async unpair(address: string): Promise<void> {
    try {
      await getNative().unpair(address);
    } catch (err) {
      throw toEscposError(err);
    }
  },

  async getConnectedDevice(): Promise<PrinterDevice | null> {
    try {
      return await getNative().getConnectedDevice();
    } catch (err) {
      throw toEscposError(err);
    }
  },

  async write(data: Uint8Array, options?: WriteOptions): Promise<number> {
    try {
      return await getNative().write(toArrayBuffer(data), {
        chunkSize: options?.chunkSize ?? DEFAULT_WRITE.chunkSize,
        delayMs: options?.delayMs ?? DEFAULT_WRITE.delayMs,
      });
    } catch (err) {
      throw toEscposError(err, 'WRITE_FAILED');
    }
  },

  async read(timeoutMs = 1000): Promise<Uint8Array> {
    try {
      const buffer = await getNative().read(timeoutMs);
      return new Uint8Array(buffer);
    } catch (err) {
      throw toEscposError(err, 'DISCONNECTED');
    }
  },

  /**
   * Connects to `address` over Bluetooth SPP and returns a `PrinterTransport`.
   */
  async transport(
    address: string,
    options?: ConnectOptions
  ): Promise<PrinterTransport> {
    await Bluetooth.connect(address, options);
    return {
      write: (data, writeOptions) => Bluetooth.write(data, writeOptions),
      disconnect: () => Bluetooth.disconnect(),
      read: (timeoutMs) => Bluetooth.read(timeoutMs),
    };
  },

  on<E extends keyof BluetoothEventMap>(
    event: E,
    listener: (payload: BluetoothEventMap[E]) => void
  ): () => void {
    const native = getNative();
    switch (event) {
      case 'deviceFound':
        return native.onDeviceFound((device) =>
          (listener as (p: BluetoothEventMap['deviceFound']) => void)(device)
        );
      case 'discoveryFinished':
        return native.onDiscoveryFinished(() =>
          (listener as (p: void) => void)(undefined)
        );
      case 'connected':
        return native.onConnected((device) =>
          (listener as (p: BluetoothEventMap['connected']) => void)(device)
        );
      case 'disconnected':
        return native.onDisconnected((address) =>
          (listener as (p: BluetoothEventMap['disconnected']) => void)({
            address,
          })
        );
      case 'connectionFailed':
        return native.onConnectionFailed((address, reason) =>
          (listener as (p: BluetoothEventMap['connectionFailed']) => void)({
            address,
            reason,
          })
        );
      case 'bluetoothStateChanged':
        return native.onBluetoothStateChanged((enabled) =>
          (listener as (p: BluetoothEventMap['bluetoothStateChanged']) => void)(
            { enabled }
          )
        );
      default:
        throw new EscposError(
          'INVALID_ARGUMENT',
          `Unknown Bluetooth event: "${String(event)}"`
        );
    }
  },
};
