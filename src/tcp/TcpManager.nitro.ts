import type { HybridObject } from 'react-native-nitro-modules';
import type { NativeWriteOptions } from '../bluetooth/BluetoothManager.nitro';

export interface NativeTcpDevice {
  /** Normalized connection identifier (`${host}:${port}`). */
  id: string;
  host: string;
  port: number;
  /** Printer name discovered via mDNS (empty string for direct / subnet connections). */
  name: string;
  /** Origin of this device entry (`'direct' | 'mdns' | 'subnet'`). */
  source: string;
  connected: boolean;
}

export interface NativeTcpConnectOptions {
  /** Printer raw TCP port (default: `9100`, range `1–65535`). */
  port: number;
  /** Socket connect timeout in milliseconds (`0` = default `5_000`). */
  timeoutMs: number;
  /** Enable TCP keep-alive probes (default: `true`). */
  keepAlive: boolean;
  /** Disable Nagle's algorithm for immediate flush (default: `true`). */
  noDelay: boolean;
}

export interface NativeTcpScanOptions {
  /** Target TCP ports for subnet probing (default: `[9100]`, each `1–65535`). */
  ports: number[];
  /** Overall scan timeout in milliseconds (default: `5_000`). */
  timeoutMs: number;
  /** Per-host TCP connect probe timeout in milliseconds (default: `300`). */
  probeTimeoutMs: number;
  /** Enable mDNS / DNS-SD (`_pdl-datastream._tcp.`) discovery (default: `true`). */
  useMdns: boolean;
  /** Enable local `/24` subnet port probing (default: `true`). */
  useSubnetScan: boolean;
  /** Optional explicit IPv4 `/24` prefix (e.g. `"192.168.1"`); empty string = auto-detect local LAN. */
  subnetPrefix: string;
}

export interface TcpManager extends HybridObject<{
  ios: 'swift';
  android: 'kotlin';
}> {
  connect(
    host: string,
    options: NativeTcpConnectOptions
  ): Promise<NativeTcpDevice>;
  disconnect(connectionId: string): Promise<void>;
  getConnectedDevices(): Promise<NativeTcpDevice[]>;
  ping(host: string, options: NativeTcpConnectOptions): Promise<boolean>;

  write(
    connectionId: string,
    data: ArrayBuffer,
    options: NativeWriteOptions
  ): Promise<number>;
  send(
    host: string,
    data: ArrayBuffer,
    connectOptions: NativeTcpConnectOptions,
    writeOptions: NativeWriteOptions
  ): Promise<number>;
  read(connectionId: string, timeoutMs: number): Promise<ArrayBuffer>;

  startScan(options: NativeTcpScanOptions): Promise<void>;
  stopScan(): Promise<void>;

  onDeviceFound(callback: (device: NativeTcpDevice) => void): () => void;
  onScanFinished(callback: () => void): () => void;
  onScanFailed(callback: (code: number, reason: string) => void): () => void;
  onConnected(callback: (device: NativeTcpDevice) => void): () => void;
  onDisconnected(
    callback: (id: string, host: string, port: number) => void
  ): () => void;
  onConnectionFailed(
    callback: (id: string, host: string, port: number, reason: string) => void
  ): () => void;
}
