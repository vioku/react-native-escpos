import { Platform } from 'react-native';
import { Bluetooth } from '../bluetooth';
import { EscposError, toEscposError } from '../errors';
import { assertIntInRange } from '../escpos/validation';
import { createHybridAccessor } from '../native';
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

const nativeBle = createHybridAccessor<NativeBleManager>(
  'BleManager',
  'BLE transport'
);

function getNative(): NativeBleManager {
  return nativeBle.get();
}

/** @internal Reset or inject cached native BLE instance (for unit tests). */
export function __setBleNativeForTests(
  mock: NativeBleManager | null = null
): void {
  nativeBle.setForTests(mock);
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

const MAX_SCAN_TIMEOUT_MS = 300_000;
const MAX_CONNECT_TIMEOUT_MS = 120_000;
const MAX_READ_TIMEOUT_MS = 600_000;
const MAX_CHUNK_SIZE = 65_536;
const MAX_DELAY_MS = 60_000;
const MIN_ATT_MTU = 23;
const MAX_ATT_MTU = 517;

const BLE_UUID_RE =
  /^([0-9a-fA-F]{4}|[0-9a-fA-F]{8}|[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})$/;

function assertValidAddress(address: string): string {
  const trimmed = address.trim();
  if (!trimmed) {
    throw new EscposError('INVALID_ARGUMENT', 'BLE address must not be empty');
  }
  return trimmed;
}

const BLE_BASE_UUID_SUFFIX = '-0000-1000-8000-00805f9b34fb';

function assertOptionalBleUuid(raw: string, fieldName: string): string {
  const trimmed = raw.trim();
  if (!trimmed) {
    return '';
  }
  if (!BLE_UUID_RE.test(trimmed)) {
    throw new EscposError(
      'INVALID_ARGUMENT',
      `Invalid BLE UUID for ${fieldName}: "${raw}"`
    );
  }
  // Expand 16-bit (4-hex) and 32-bit (8-hex) Bluetooth SIG short UUIDs to canonical 128-bit
  // form so both Android `UUID.fromString()` and iOS `CBUUID(string:)` accept them identically.
  if (trimmed.length === 4) {
    return `0000${trimmed.toLowerCase()}${BLE_BASE_UUID_SUFFIX}`;
  }
  if (trimmed.length === 8) {
    return `${trimmed.toLowerCase()}${BLE_BASE_UUID_SUFFIX}`;
  }
  return trimmed.toLowerCase();
}

function assertValidMtu(mtu: number): number {
  assertIntInRange(mtu, 0, MAX_ATT_MTU, 'mtu');
  if (mtu !== 0 && mtu < MIN_ATT_MTU) {
    throw new EscposError(
      'INVALID_ARGUMENT',
      `mtu must be 0 (auto) or an integer in ${MIN_ATT_MTU}..=${MAX_ATT_MTU} (got ${mtu})`
    );
  }
  return mtu;
}

export const Ble = {
  isSupported(): boolean {
    if (Platform.OS !== 'android' && Platform.OS !== 'ios') {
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

  /**
   * On Android, opens the system dialog requesting the user to enable Bluetooth.
   * On iOS, Apple does not allow apps to toggle Bluetooth programmatically, so
   * this returns the current `Ble.isEnabled()` state without throwing.
   */
  async requestEnable(): Promise<boolean> {
    if (Platform.OS === 'android') {
      return Bluetooth.requestEnable();
    }
    return Ble.isEnabled();
  },

  hasPermissions(): boolean {
    if (Platform.OS !== 'android' && Platform.OS !== 'ios') {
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
      const timeoutMs = assertIntInRange(
        options?.timeoutMs ?? DEFAULT_SCAN.timeoutMs,
        0,
        MAX_SCAN_TIMEOUT_MS,
        'timeoutMs'
      );
      const rawUuids = options?.serviceUuids ?? DEFAULT_SCAN.serviceUuids;
      const serviceUuids = rawUuids
        .map((u) => assertOptionalBleUuid(u, 'serviceUuids'))
        .filter((u) => u.length > 0);
      await getNative().startScan({
        timeoutMs,
        serviceUuids,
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
      const normalizedAddress = assertValidAddress(address);
      const timeoutMs = assertIntInRange(
        options?.timeoutMs ?? DEFAULT_CONNECT.timeoutMs,
        0,
        MAX_CONNECT_TIMEOUT_MS,
        'timeoutMs'
      );
      const serviceUuid = assertOptionalBleUuid(
        options?.serviceUuid ?? DEFAULT_CONNECT.serviceUuid,
        'serviceUuid'
      );
      const writeCharacteristicUuid = assertOptionalBleUuid(
        options?.writeCharacteristicUuid ??
          DEFAULT_CONNECT.writeCharacteristicUuid,
        'writeCharacteristicUuid'
      );
      const notifyCharacteristicUuid = assertOptionalBleUuid(
        options?.notifyCharacteristicUuid ??
          DEFAULT_CONNECT.notifyCharacteristicUuid,
        'notifyCharacteristicUuid'
      );
      const mtu = assertValidMtu(options?.mtu ?? DEFAULT_CONNECT.mtu);
      return await getNative().connect(normalizedAddress, {
        timeoutMs,
        serviceUuid,
        writeCharacteristicUuid,
        notifyCharacteristicUuid,
        mtu,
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
        MAX_READ_TIMEOUT_MS,
        'timeoutMs'
      );
      const buffer = await getNative().read(timeout);
      return new Uint8Array(buffer);
    } catch (err) {
      throw toEscposError(err, 'DISCONNECTED');
    }
  },

  /**
   * Connects to `address` over BLE GATT and returns a lifecycle-guarded `PrinterTransport`.
   */
  async transport(
    address: string,
    options?: BleConnectOptions
  ): Promise<PrinterTransport> {
    const device = await Ble.connect(address, options);
    let closed = false;

    const unsub = Ble.on('disconnected', ({ address: discAddr }) => {
      if (discAddr.toLowerCase() === device.address.toLowerCase()) {
        closed = true;
        unsub();
      }
    });

    const assertOpen = () => {
      if (closed) {
        throw new EscposError(
          'DISCONNECTED',
          `BLE transport for ${device.address} is closed`
        );
      }
    };

    return {
      write: async (data, writeOptions) => {
        assertOpen();
        return Ble.write(data, writeOptions);
      },
      read: async (timeoutMs) => {
        assertOpen();
        return Ble.read(timeoutMs);
      },
      disconnect: async () => {
        if (closed) {
          return;
        }
        closed = true;
        unsub();
        await Ble.disconnect();
      },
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
        return native.onBluetoothStateChanged((enabled) =>
          (listener as (p: BleEventMap['bluetoothStateChanged']) => void)({
            enabled,
          })
        );
      default:
        throw new EscposError(
          'INVALID_ARGUMENT',
          `Unknown BLE event: "${String(event)}"`
        );
    }
  },
};
