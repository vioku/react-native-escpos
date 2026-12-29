import { Platform } from 'react-native';
import { NitroModules } from 'react-native-nitro-modules';
import { EscposError, toEscposError } from '../errors';
import { ReceiptBuilder } from '../escpos/receipt';
import { assertIntInRange } from '../escpos/validation';
import {
  toArrayBuffer,
  type PrinterTransport,
  type WriteOptions,
} from '../transport';
import type {
  NativeTcpDevice,
  TcpManager as NativeTcpManager,
} from './TcpManager.nitro';

export type TcpDeviceSource = 'direct' | 'mdns' | 'subnet';

export interface TcpDevice {
  /** Canonical connection identifier (`${host}:${port}`, lowercase, bracketed IPv6). */
  id: string;
  host: string;
  port: number;
  /** Printer name discovered via mDNS (empty string for direct / subnet connections). */
  name: string;
  source: TcpDeviceSource;
  connected: boolean;
}

export interface TcpConnectOptions {
  /** Printer raw TCP port (default: `9100`, range `1–65535`). */
  port?: number;
  /** DNS + socket connect timeout in milliseconds (default: `5_000`; `0` uses default). */
  timeoutMs?: number;
  /** Enable TCP keep-alive probes (default: `true`). */
  keepAlive?: boolean;
  /** Disable Nagle's algorithm for immediate flush (default: `true`). */
  noDelay?: boolean;
}

export interface TcpSendOptions extends TcpConnectOptions {
  write?: WriteOptions;
}

export interface TcpScanOptions {
  /** Single target TCP port for subnet probing (default: `9100`, range `1–65535`). Ignored if `ports` is provided. */
  port?: number;
  /** Multiple target TCP ports for subnet probing (e.g. `[9100, 9101, 9102]` for multi-printer servers). */
  ports?: number[];
  /** Overall scan timeout in milliseconds (default: `max(5_000, ports.length * 3_500)`; `0` uses default). */
  timeoutMs?: number;
  /** Per-host TCP connect probe timeout in milliseconds (default: `300`; `0` uses default). */
  probeTimeoutMs?: number;
  /** Enable mDNS / DNS-SD (`_pdl-datastream._tcp.`) discovery (default: `true`). */
  useMdns?: boolean;
  /** Enable local `/24` subnet port probing (default: `true`). */
  useSubnetScan?: boolean;
  /** Optional explicit IPv4 `/24` prefix (e.g. `"192.168.1"`); omit to auto-detect local LAN. */
  subnetPrefix?: string;
}

export interface TcpEventMap {
  deviceFound: TcpDevice;
  scanFinished: void;
  scanFailed: { code: number; reason: string };
  connected: TcpDevice;
  disconnected: { id: string; host: string; port: number };
  connectionFailed: { id: string; host: string; port: number; reason: string };
}

let cachedNative: NativeTcpManager | null = null;

function getNative(): NativeTcpManager {
  if (Platform.OS !== 'android' && Platform.OS !== 'ios') {
    throw new EscposError(
      'UNSUPPORTED_PLATFORM',
      `@vioku/react-native-escpos TCP transport only supports Android and iOS (current platform: ${Platform.OS})`
    );
  }
  if (!cachedNative) {
    cachedNative =
      NitroModules.createHybridObject<NativeTcpManager>('TcpManager');
  }
  return cachedNative;
}

/** @internal Reset or inject cached native TCP instance (for unit tests). */
export function __setTcpNativeForTests(
  mock: NativeTcpManager | null = null
): void {
  cachedNative = mock;
}

const DEFAULT_CONNECT: Required<TcpConnectOptions> = {
  port: 9100,
  timeoutMs: 5_000,
  keepAlive: true,
  noDelay: true,
};

const DEFAULT_SCAN = {
  port: 9100,
  timeoutMs: 5_000,
  probeTimeoutMs: 300,
  useMdns: true,
  useSubnetScan: true,
  subnetPrefix: '',
} as const;

const DEFAULT_WRITE: Required<WriteOptions> = {
  chunkSize: 4096,
  delayMs: 0,
};

function toTcpDevice(native: NativeTcpDevice): TcpDevice {
  const source: TcpDeviceSource =
    native.source === 'mdns' || native.source === 'subnet'
      ? native.source
      : 'direct';
  return {
    id: native.id,
    host: native.host,
    port: native.port,
    name: native.name,
    source,
    connected: native.connected,
  };
}

const MAX_TIMEOUT_MS = 600_000;
const MAX_SCAN_TIMEOUT_MS = 300_000;
const MAX_PROBE_TIMEOUT_MS = 30_000;
const MAX_CHUNK_SIZE = 16 * 1024 * 1024;
const MAX_DELAY_MS = 60_000;

function assertValidHost(host: string): string {
  const trimmed = host.trim();
  if (!trimmed) {
    throw new EscposError('INVALID_ARGUMENT', 'TCP host must not be empty');
  }
  return trimmed;
}

function assertValidPort(port: number): number {
  return assertIntInRange(port, 1, 65535, 'port');
}

function assertValidSubnetPrefix(prefix: string): string {
  const trimmed = prefix.trim();
  if (!trimmed) {
    return '';
  }
  const parts = trimmed.split('.');
  if (
    parts.length !== 3 ||
    parts.some((p) => {
      if (!/^\d{1,3}$/.test(p)) return true;
      const n = Number(p);
      return n < 0 || n > 255;
    })
  ) {
    throw new EscposError(
      'INVALID_ARGUMENT',
      `Invalid IPv4 subnetPrefix (expected e.g. "192.168.1"): ${prefix}`
    );
  }
  return parts.map((p) => String(Number(p))).join('.');
}

function assertConnectionId(connectionId: string): string {
  const trimmed = connectionId.trim();
  if (!trimmed) {
    throw new EscposError(
      'INVALID_ARGUMENT',
      'TCP connectionId must not be empty'
    );
  }
  return trimmed;
}

export const Tcp = {
  isSupported(): boolean {
    return Platform.OS === 'android' || Platform.OS === 'ios';
  },

  async connect(host: string, options?: TcpConnectOptions): Promise<TcpDevice> {
    try {
      const normalizedHost = assertValidHost(host);
      const port = assertValidPort(options?.port ?? DEFAULT_CONNECT.port);
      const timeoutMs = assertIntInRange(
        options?.timeoutMs ?? DEFAULT_CONNECT.timeoutMs,
        0,
        MAX_TIMEOUT_MS,
        'timeoutMs'
      );
      const dev = await getNative().connect(normalizedHost, {
        port,
        timeoutMs,
        keepAlive: options?.keepAlive ?? DEFAULT_CONNECT.keepAlive,
        noDelay: options?.noDelay ?? DEFAULT_CONNECT.noDelay,
      });
      return toTcpDevice(dev);
    } catch (err) {
      throw toEscposError(err, 'CONNECTION_FAILED');
    }
  },

  /**
   * Closes a specific TCP connection (`connectionId`, e.g. `"192.168.1.100:9100"`),
   * or closes **all** active TCP connections when omitted.
   */
  async disconnect(connectionId?: string): Promise<void> {
    try {
      await getNative().disconnect(connectionId?.trim() ?? '');
    } catch (err) {
      throw toEscposError(err);
    }
  },

  async getConnectedDevices(): Promise<TcpDevice[]> {
    try {
      const list = await getNative().getConnectedDevices();
      return list.map(toTcpDevice);
    } catch (err) {
      throw toEscposError(err);
    }
  },

  /**
   * Probes whether a network printer at `host:port` accepts TCP connections
   * without adding it to the active connection pool.
   */
  async ping(host: string, options?: TcpConnectOptions): Promise<boolean> {
    try {
      const normalizedHost = assertValidHost(host);
      const port = assertValidPort(options?.port ?? DEFAULT_CONNECT.port);
      const timeoutMs = assertIntInRange(
        options?.timeoutMs ?? DEFAULT_CONNECT.timeoutMs,
        0,
        MAX_TIMEOUT_MS,
        'timeoutMs'
      );
      return await getNative().ping(normalizedHost, {
        port,
        timeoutMs,
        keepAlive: options?.keepAlive ?? DEFAULT_CONNECT.keepAlive,
        noDelay: options?.noDelay ?? DEFAULT_CONNECT.noDelay,
      });
    } catch (err) {
      throw toEscposError(err);
    }
  },

  async write(
    connectionId: string,
    data: Uint8Array,
    options?: WriteOptions
  ): Promise<number> {
    try {
      const id = assertConnectionId(connectionId);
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
      return await getNative().write(id, toArrayBuffer(data), {
        chunkSize,
        delayMs,
      });
    } catch (err) {
      throw toEscposError(err, 'WRITE_FAILED');
    }
  },

  async read(connectionId: string, timeoutMs = 1000): Promise<Uint8Array> {
    try {
      const id = assertConnectionId(connectionId);
      const timeout = assertIntInRange(
        timeoutMs,
        0,
        MAX_TIMEOUT_MS,
        'timeoutMs'
      );
      const buffer = await getNative().read(id, timeout);
      return new Uint8Array(buffer);
    } catch (err) {
      throw toEscposError(err, 'DISCONNECTED');
    }
  },

  async startScan(options?: TcpScanOptions): Promise<void> {
    try {
      const rawPorts =
        options?.ports && options.ports.length > 0
          ? options.ports
          : [options?.port ?? DEFAULT_SCAN.port];
      const ports = Array.from(new Set(rawPorts.map(assertValidPort)));
      // Pass `0` when omitted so native `TcpScanner` is the single source of truth for default timeout.
      const timeoutMs = assertIntInRange(
        options?.timeoutMs ?? 0,
        0,
        MAX_SCAN_TIMEOUT_MS,
        'timeoutMs'
      );
      const probeTimeoutMs = assertIntInRange(
        options?.probeTimeoutMs ?? DEFAULT_SCAN.probeTimeoutMs,
        0,
        MAX_PROBE_TIMEOUT_MS,
        'probeTimeoutMs'
      );
      const useMdns = options?.useMdns ?? DEFAULT_SCAN.useMdns;
      const useSubnetScan =
        options?.useSubnetScan ?? DEFAULT_SCAN.useSubnetScan;
      if (!useMdns && !useSubnetScan) {
        throw new EscposError(
          'INVALID_ARGUMENT',
          'At least one of useMdns or useSubnetScan must be true'
        );
      }
      const subnetPrefix = assertValidSubnetPrefix(options?.subnetPrefix ?? '');
      await getNative().startScan({
        ports,
        timeoutMs,
        probeTimeoutMs,
        useMdns,
        useSubnetScan,
        subnetPrefix,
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

  /**
   * Native one-shot print helper: opens an ephemeral TCP socket outside the active connection
   * pool, writes `data` (building a `ReceiptBuilder` if passed), flushes, and immediately closes
   * the socket (sending TCP FIN / EOF).
   *
   * Safe for concurrent calls to multi-client print servers (e.g. PrtEasyServer / Windows
   * spoolers) and does not disturb any persistent `Tcp.connect()` session. Note: many hardware
   * LAN printers only accept one simultaneous TCP socket — close any open persistent connection
   * to the same `host:port` before calling `Tcp.send()` against single-client hardware printers.
   */
  async send(
    host: string,
    data: Uint8Array | ReceiptBuilder,
    options?: TcpSendOptions
  ): Promise<number> {
    try {
      const normalizedHost = assertValidHost(host);
      const port = assertValidPort(options?.port ?? DEFAULT_CONNECT.port);
      const timeoutMs = assertIntInRange(
        options?.timeoutMs ?? DEFAULT_CONNECT.timeoutMs,
        0,
        MAX_TIMEOUT_MS,
        'timeoutMs'
      );
      const chunkSize = assertIntInRange(
        options?.write?.chunkSize ?? DEFAULT_WRITE.chunkSize,
        0,
        MAX_CHUNK_SIZE,
        'chunkSize'
      );
      const delayMs = assertIntInRange(
        options?.write?.delayMs ?? DEFAULT_WRITE.delayMs,
        0,
        MAX_DELAY_MS,
        'delayMs'
      );
      const payload =
        data instanceof ReceiptBuilder ? await data.build() : data;
      return await getNative().send(
        normalizedHost,
        toArrayBuffer(payload),
        {
          port,
          timeoutMs,
          keepAlive: options?.keepAlive ?? DEFAULT_CONNECT.keepAlive,
          noDelay: options?.noDelay ?? DEFAULT_CONNECT.noDelay,
        },
        {
          chunkSize,
          delayMs,
        }
      );
    } catch (err) {
      throw toEscposError(err, 'WRITE_FAILED');
    }
  },

  /**
   * Connects to `host` over TCP/IP and returns a lifecycle-guarded `PrinterTransport`.
   *
   * If this connection is closed or superseded by a later `Tcp.connect()` to the same
   * `host:port`, subsequent `write()` / `read()` calls on this stale transport immediately
   * throw `EscposError('DISCONNECTED')` instead of silently writing to the newer connection.
   */
  async transport(
    host: string,
    options?: TcpConnectOptions
  ): Promise<PrinterTransport> {
    const device = await Tcp.connect(host, options);
    let closed = false;

    const unsub = Tcp.on('disconnected', ({ id }) => {
      if (id === device.id) {
        closed = true;
        unsub();
      }
    });

    const assertOpen = () => {
      if (closed) {
        throw new EscposError(
          'DISCONNECTED',
          `TCP transport for ${device.id} is closed`
        );
      }
    };

    return {
      write: async (data, writeOptions) => {
        assertOpen();
        return Tcp.write(device.id, data, writeOptions);
      },
      read: async (timeoutMs) => {
        assertOpen();
        return Tcp.read(device.id, timeoutMs);
      },
      disconnect: async () => {
        if (closed) {
          return;
        }
        closed = true;
        unsub();
        await Tcp.disconnect(device.id);
      },
    };
  },

  on<E extends keyof TcpEventMap>(
    event: E,
    listener: (payload: TcpEventMap[E]) => void
  ): () => void {
    const native = getNative();
    switch (event) {
      case 'deviceFound':
        return native.onDeviceFound((dev) =>
          (listener as (p: TcpEventMap['deviceFound']) => void)(
            toTcpDevice(dev)
          )
        );
      case 'scanFinished':
        return native.onScanFinished(() =>
          (listener as (p: void) => void)(undefined)
        );
      case 'scanFailed':
        return native.onScanFailed((code, reason) =>
          (listener as (p: TcpEventMap['scanFailed']) => void)({
            code,
            reason,
          })
        );
      case 'connected':
        return native.onConnected((dev) =>
          (listener as (p: TcpEventMap['connected']) => void)(toTcpDevice(dev))
        );
      case 'disconnected':
        return native.onDisconnected((id, host, port) =>
          (listener as (p: TcpEventMap['disconnected']) => void)({
            id,
            host,
            port,
          })
        );
      case 'connectionFailed':
        return native.onConnectionFailed((id, host, port, reason) =>
          (listener as (p: TcpEventMap['connectionFailed']) => void)({
            id,
            host,
            port,
            reason,
          })
        );
      default:
        throw new EscposError(
          'INVALID_ARGUMENT',
          `Unknown TCP event: "${String(event)}"`
        );
    }
  },
};
