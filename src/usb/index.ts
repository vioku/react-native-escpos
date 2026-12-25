import { Platform } from 'react-native';
import { NitroModules } from 'react-native-nitro-modules';
import { EscposError, toEscposError } from '../errors';
import {
  toArrayBuffer,
  type PrinterTransport,
  type WriteOptions,
} from '../transport';
import type {
  NativeUsbDevice,
  UsbManager as NativeUsbManager,
} from './UsbManager.nitro';

export type UsbDevice = NativeUsbDevice;

export interface UsbListOptions {
  /** Filter to USB Printer Class (`0x07`) and bulk-OUT printer candidates (default: `true`). */
  onlyPrinters?: boolean;
}

export interface UsbConnectOptions {
  /** Automatically request Android USB permission if not yet granted (default: `true`). */
  autoRequestPermission?: boolean;
  /** Permission prompt timeout in milliseconds when `autoRequestPermission` is true (default: `30_000`; `0` uses default). */
  permissionTimeoutMs?: number;
  /** Bulk transfer write timeout per chunk in milliseconds (default: `5_000`; `0` uses default). */
  timeoutMs?: number;
  /** Optional explicit USB interface index (default: `-1` = auto-discover Printer Class -> bulk OUT). */
  interfaceIndex?: number;
  /** Force claim interface (`claimInterface(iface, force)`) to detach kernel driver if needed (default: `true`). */
  forceClaim?: boolean;
}

export interface UsbEventMap {
  deviceAttached: UsbDevice;
  deviceDetached: { id: string; vendorId: number; productId: number };
  connected: UsbDevice;
  disconnected: { id: string };
  connectionFailed: { id: string; reason: string };
}

let cachedNative: NativeUsbManager | null = null;

function getNative(): NativeUsbManager {
  if (Platform.OS !== 'android') {
    throw new EscposError(
      'UNSUPPORTED_PLATFORM',
      `@vioku/react-native-escpos only supports Android (current platform: ${Platform.OS})`
    );
  }
  if (!cachedNative) {
    cachedNative =
      NitroModules.createHybridObject<NativeUsbManager>('UsbManager');
  }
  return cachedNative;
}

/** @internal Reset or inject cached native USB instance (for unit tests). */
export function __setUsbNativeForTests(
  mock: NativeUsbManager | null = null
): void {
  cachedNative = mock;
}

const DEFAULT_CONNECT: Required<UsbConnectOptions> = {
  autoRequestPermission: true,
  permissionTimeoutMs: 30_000,
  timeoutMs: 5_000,
  interfaceIndex: -1,
  forceClaim: true,
};

const DEFAULT_WRITE: Required<WriteOptions> = {
  chunkSize: 4096,
  delayMs: 0,
};

function assertDeviceId(deviceId: string): string {
  const trimmed = deviceId.trim();
  if (!trimmed) {
    throw new EscposError('INVALID_ARGUMENT', 'USB deviceId must not be empty');
  }
  return trimmed;
}

function assertNonNegative(value: number, fieldName: string): number {
  if (!Number.isFinite(value) || value < 0) {
    throw new EscposError(
      'INVALID_ARGUMENT',
      `${fieldName} must be a non-negative number (received ${value})`
    );
  }
  return value;
}

function assertInterfaceIndex(index: number): number {
  if (!Number.isInteger(index) || index < -1) {
    throw new EscposError(
      'INVALID_ARGUMENT',
      `interfaceIndex must be -1 (auto) or a non-negative integer (received ${index})`
    );
  }
  return index;
}

export const Usb = {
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

  async getDevices(options?: UsbListOptions): Promise<UsbDevice[]> {
    try {
      return await getNative().getDevices(options?.onlyPrinters ?? true);
    } catch (err) {
      throw toEscposError(err);
    }
  },

  hasPermission(deviceId: string): boolean {
    if (Platform.OS !== 'android') {
      return false;
    }
    const trimmed = deviceId.trim();
    if (!trimmed) {
      return false;
    }
    try {
      return getNative().hasPermission(trimmed);
    } catch {
      return false;
    }
  },

  async requestPermission(
    deviceId: string,
    timeoutMs = 30_000
  ): Promise<boolean> {
    try {
      const id = assertDeviceId(deviceId);
      const timeout = assertNonNegative(timeoutMs, 'timeoutMs');
      return await getNative().requestPermission(id, timeout);
    } catch (err) {
      throw toEscposError(err, 'PERMISSION_DENIED');
    }
  },

  async connect(
    deviceId: string,
    options?: UsbConnectOptions
  ): Promise<UsbDevice> {
    try {
      const id = assertDeviceId(deviceId);
      const permissionTimeoutMs = assertNonNegative(
        options?.permissionTimeoutMs ?? DEFAULT_CONNECT.permissionTimeoutMs,
        'permissionTimeoutMs'
      );
      const timeoutMs = assertNonNegative(
        options?.timeoutMs ?? DEFAULT_CONNECT.timeoutMs,
        'timeoutMs'
      );
      const interfaceIndex = assertInterfaceIndex(
        options?.interfaceIndex ?? DEFAULT_CONNECT.interfaceIndex
      );
      return await getNative().connect(id, {
        autoRequestPermission:
          options?.autoRequestPermission ??
          DEFAULT_CONNECT.autoRequestPermission,
        permissionTimeoutMs,
        timeoutMs,
        interfaceIndex,
        forceClaim: options?.forceClaim ?? DEFAULT_CONNECT.forceClaim,
      });
    } catch (err) {
      throw toEscposError(err, 'CONNECTION_FAILED');
    }
  },

  /**
   * Closes a specific USB connection (`deviceId`, e.g. `"/dev/bus/usb/001/002"`),
   * or closes **all** active USB connections when omitted.
   */
  async disconnect(deviceId?: string): Promise<void> {
    try {
      await getNative().disconnect(deviceId?.trim() ?? '');
    } catch (err) {
      throw toEscposError(err);
    }
  },

  async getConnectedDevices(): Promise<UsbDevice[]> {
    try {
      return await getNative().getConnectedDevices();
    } catch (err) {
      throw toEscposError(err);
    }
  },

  async write(
    deviceId: string,
    data: Uint8Array,
    options?: WriteOptions
  ): Promise<number> {
    try {
      const id = assertDeviceId(deviceId);
      const chunkSize = assertNonNegative(
        options?.chunkSize ?? DEFAULT_WRITE.chunkSize,
        'chunkSize'
      );
      const delayMs = assertNonNegative(
        options?.delayMs ?? DEFAULT_WRITE.delayMs,
        'delayMs'
      );
      return await getNative().write(id, toArrayBuffer(data), {
        chunkSize,
        delayMs,
      });
    } catch (err) {
      throw toEscposError(err, 'WRITE_FAILED');
    }
  },

  async read(deviceId: string, timeoutMs = 1000): Promise<Uint8Array> {
    try {
      const id = assertDeviceId(deviceId);
      const timeout = assertNonNegative(timeoutMs, 'timeoutMs');
      const buffer = await getNative().read(id, timeout);
      return new Uint8Array(buffer);
    } catch (err) {
      throw toEscposError(err, 'DISCONNECTED');
    }
  },

  /**
   * Connects to `deviceId` over Android USB Host / OTG and returns a lifecycle-guarded
   * `PrinterTransport`.
   *
   * If this connection is closed, unplugged, or superseded by a later `Usb.connect()` to the
   * same device, subsequent `write()` / `read()` calls on this stale transport immediately throw
   * `EscposError('DISCONNECTED')`.
   */
  async transport(
    deviceId: string,
    options?: UsbConnectOptions
  ): Promise<PrinterTransport> {
    const device = await Usb.connect(deviceId, options);
    let closed = false;

    const unsub = Usb.on('disconnected', ({ id }) => {
      if (id === device.id) {
        closed = true;
        unsub();
      }
    });

    const assertOpen = () => {
      if (closed) {
        throw new EscposError(
          'DISCONNECTED',
          `USB transport for ${device.id} is closed`
        );
      }
    };

    return {
      write: async (data, writeOptions) => {
        assertOpen();
        return Usb.write(device.id, data, writeOptions);
      },
      read: async (timeoutMs) => {
        assertOpen();
        return Usb.read(device.id, timeoutMs);
      },
      disconnect: async () => {
        if (closed) {
          return;
        }
        closed = true;
        unsub();
        await Usb.disconnect(device.id);
      },
    };
  },

  on<E extends keyof UsbEventMap>(
    event: E,
    listener: (payload: UsbEventMap[E]) => void
  ): () => void {
    const native = getNative();
    switch (event) {
      case 'deviceAttached':
        return native.onDeviceAttached((dev) =>
          (listener as (p: UsbEventMap['deviceAttached']) => void)(dev)
        );
      case 'deviceDetached':
        return native.onDeviceDetached((id, vendorId, productId) =>
          (listener as (p: UsbEventMap['deviceDetached']) => void)({
            id,
            vendorId,
            productId,
          })
        );
      case 'connected':
        return native.onConnected((dev) =>
          (listener as (p: UsbEventMap['connected']) => void)(dev)
        );
      case 'disconnected':
        return native.onDisconnected((id) =>
          (listener as (p: UsbEventMap['disconnected']) => void)({ id })
        );
      case 'connectionFailed':
        return native.onConnectionFailed((id, reason) =>
          (listener as (p: UsbEventMap['connectionFailed']) => void)({
            id,
            reason,
          })
        );
      default:
        throw new EscposError(
          'INVALID_ARGUMENT',
          `Unknown USB event: "${String(event)}"`
        );
    }
  },
};
