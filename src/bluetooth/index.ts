import { Platform } from 'react-native';
import { EscposError, toEscposError } from '../errors';
import { assertIntInRange } from '../escpos/validation';
import { createHybridAccessor } from '../native';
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

const nativeBluetooth = createHybridAccessor<NativeBluetoothManager>(
  'BluetoothManager',
  'Bluetooth Classic (SPP) transport',
  ['android']
);

function getNative(): NativeBluetoothManager {
  return nativeBluetooth.get();
}

/** @internal Reset or inject cached native instance (for unit tests). */
export function __setBluetoothNativeForTests(
  mock: NativeBluetoothManager | null = null
): void {
  nativeBluetooth.setForTests(mock);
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

const MAX_TIMEOUT_MS = 600_000;
const MAX_CHUNK_SIZE = 16 * 1024 * 1024;
const MAX_DELAY_MS = 60_000;

function assertAddress(address: string): string {
  const trimmed = address.trim();
  if (!trimmed) {
    throw new EscposError(
      'INVALID_ARGUMENT',
      'Bluetooth address must not be empty'
    );
  }
  return trimmed;
}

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
      const normalizedAddress = assertAddress(address);
      const timeoutMs = assertIntInRange(
        options?.timeoutMs ?? DEFAULT_CONNECT.timeoutMs,
        0,
        MAX_TIMEOUT_MS,
        'timeoutMs'
      );
      return await getNative().connect(normalizedAddress, {
        timeoutMs,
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
      const normalizedAddress = assertAddress(address);
      await getNative().unpair(normalizedAddress);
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
      const chunkSize = assertIntInRange(
        options?.chunkSize ?? DEFAULT_WRITE.chunkSize,
        0,
        MAX_CHUNK_SIZE,
        'chunkSize'
      );
      const delayMs = assertIntInRange(
        options?.delayMs ?? DEFAULT_WRITE.delayMs,
        0,
        MAX_DELAY_MS,
        'delayMs'
      );
      return await getNative().write(toArrayBuffer(data), {
        chunkSize,
        delayMs,
      });
    } catch (err) {
      throw toEscposError(err, 'WRITE_FAILED');
    }
  },

  async read(timeoutMs = 1000): Promise<Uint8Array> {
    try {
      const timeout = assertIntInRange(
        timeoutMs,
        0,
        MAX_TIMEOUT_MS,
        'timeoutMs'
      );
      const buffer = await getNative().read(timeout);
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
