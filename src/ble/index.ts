import { Platform } from 'react-native';
import { NitroModules } from 'react-native-nitro-modules';
import { Bluetooth } from '../bluetooth';
import { EscposError, toEscposError } from '../errors';
import {
  toArrayBuffer,
  type PrinterTransport,
  type WriteOptions,
} from '../transport';
import type {
  BleManager as NativeBleManager,
  NativeBleDevice,
} from './BleManager.nitro';

export type BleDevice = NativeBleDevice;

export interface BleScanOptions {
  /** Optional scan timeout in milliseconds (default: `10_000`; `0` scans until `stopScan()`). */
  timeoutMs?: number;
  /** Optional GATT service UUID filters (default: `[]` — scan all nearby BLE devices). */
  serviceUuids?: string[];
}

export interface BleConnectOptions {
  /** Connection + service discovery timeout in milliseconds (default: `10_000`). */
  timeoutMs?: number;
  /** Optional explicit GATT service UUID (omit for automatic thermal printer discovery). */
  serviceUuid?: string;
  /** Optional explicit write characteristic UUID (omit for automatic discovery). */
  writeCharacteristicUuid?: string;
  /** Optional explicit notify/indicate characteristic UUID for two-way `read()`. */
  notifyCharacteristicUuid?: string;
  /** Requested ATT MTU size (default: `512`; set `0` to skip MTU negotiation). */
  mtu?: number;
  /** Automatically retry once on transient Android GATT status 133 error (default: `true`). */
  autoRetry?: boolean;
}

export interface BleEventMap {
  deviceFound: BleDevice;
  scanFinished: void;
  scanFailed: { code: number; reason: string };
  connected: BleDevice;
  disconnected: { address: string };
  connectionFailed: { address: string; reason: string };
  bluetoothStateChanged: { enabled: boolean };
}

let cachedNative: NativeBleManager | null = null;

function getNative(): NativeBleManager {
  if (Platform.OS !== 'android') {
    throw new EscposError(
      'UNSUPPORTED_PLATFORM',
      `@vioku/react-native-escpos only supports Android (current platform: ${Platform.OS})`
    );
  }
  if (!cachedNative) {
    cachedNative =
      NitroModules.createHybridObject<NativeBleManager>('BleManager');
  }
  return cachedNative;
}

/** @internal Reset or inject cached native BLE instance (for unit tests). */
export function __setBleNativeForTests(
  mock: NativeBleManager | null = null
): void {
  cachedNative = mock;
}

const DEFAULT_SCAN: Required<BleScanOptions> = {
  timeoutMs: 10_000,
  serviceUuids: [],
};

const DEFAULT_CONNECT: Required<BleConnectOptions> = {
  timeoutMs: 10_000,
  serviceUuid: '',
  writeCharacteristicUuid: '',
  notifyCharacteristicUuid: '',
  mtu: 512,
  autoRetry: true,
};

const DEFAULT_WRITE: Required<WriteOptions> = {
  chunkSize: 0, // 0 = auto-size to (negotiatedMtu - 3) in native BleConnection
  delayMs: 0,
};

export const Ble = {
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

  /** Opens the Android system dialog requesting the user to enable Bluetooth. */
  async requestEnable(): Promise<boolean> {
    return Bluetooth.requestEnable();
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

  async startScan(options?: BleScanOptions): Promise<void> {
    try {
      await getNative().startScan({
        timeoutMs: options?.timeoutMs ?? DEFAULT_SCAN.timeoutMs,
        serviceUuids: options?.serviceUuids ?? DEFAULT_SCAN.serviceUuids,
      });
    } catch (err) {
      throw toEscposError(err);
    }
  },

  async stopScan(): Promise<void> {
    try {
      await getNative().stopScan();
    } catch (err) {
      throw toEscposError(err);
    }
  },

  async connect(
    address: string,
    options?: BleConnectOptions
  ): Promise<BleDevice> {
    try {
      return await getNative().connect(address, {
        timeoutMs: options?.timeoutMs ?? DEFAULT_CONNECT.timeoutMs,
        serviceUuid: options?.serviceUuid ?? DEFAULT_CONNECT.serviceUuid,
        writeCharacteristicUuid:
          options?.writeCharacteristicUuid ??
          DEFAULT_CONNECT.writeCharacteristicUuid,
        notifyCharacteristicUuid:
          options?.notifyCharacteristicUuid ??
          DEFAULT_CONNECT.notifyCharacteristicUuid,
        mtu: options?.mtu ?? DEFAULT_CONNECT.mtu,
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

  async getConnectedDevice(): Promise<BleDevice | null> {
    try {
      return await getNative().getConnectedDevice();
    } catch (err) {
      throw toEscposError(err);
    }
  },

  /** Returns the negotiated ATT MTU for the active BLE connection (23 when disconnected). */
  getNegotiatedMtu(): number {
    try {
      return getNative().getNegotiatedMtu();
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
   * Connects to `address` over BLE GATT and returns a `PrinterTransport`.
   */
  async transport(
    address: string,
    options?: BleConnectOptions
  ): Promise<PrinterTransport> {
    await Ble.connect(address, options);
    return {
      write: (data, writeOptions) => Ble.write(data, writeOptions),
      disconnect: () => Ble.disconnect(),
      read: (timeoutMs) => Ble.read(timeoutMs),
    };
  },

  on<E extends keyof BleEventMap>(
    event: E,
    listener: (payload: BleEventMap[E]) => void
  ): () => void {
    const native = getNative();
    switch (event) {
      case 'deviceFound':
        return native.onDeviceFound((device) =>
          (listener as (p: BleEventMap['deviceFound']) => void)(device)
        );
      case 'scanFinished':
        return native.onScanFinished(() =>
          (listener as (p: void) => void)(undefined)
        );
      case 'scanFailed':
        return native.onScanFailed((code, reason) =>
          (listener as (p: BleEventMap['scanFailed']) => void)({ code, reason })
        );
      case 'connected':
        return native.onConnected((device) =>
          (listener as (p: BleEventMap['connected']) => void)(device)
        );
      case 'disconnected':
        return native.onDisconnected((address) =>
          (listener as (p: BleEventMap['disconnected']) => void)({ address })
        );
      case 'connectionFailed':
        return native.onConnectionFailed((address, reason) =>
          (listener as (p: BleEventMap['connectionFailed']) => void)({
            address,
            reason,
          })
        );
      case 'bluetoothStateChanged':
        return Bluetooth.on(
          'bluetoothStateChanged',
          listener as (p: BleEventMap['bluetoothStateChanged']) => void
        );
      default:
        throw new EscposError(
          'INVALID_ARGUMENT',
          `Unknown BLE event: "${String(event)}"`
        );
    }
  },
};
