import {
  afterEach,
  beforeEach,
  describe,
  expect,
  it,
  jest,
} from '@jest/globals';
import { Platform } from 'react-native';
import { EscposError } from '../errors';
import { Escpos, __setEscposNativeForTests } from '../escpos';
import type { EscposEncoder as NativeEscposEncoder } from '../escpos/EscposEncoder.nitro';
import { createTcpPrinter } from '../printer';
import { mapTcpScanError } from '../react';
import { Tcp, __setTcpNativeForTests } from '../tcp';
import type {
  NativeTcpConnectOptions,
  TcpManager as NativeTcpManager,
} from '../tcp/TcpManager.nitro';

describe('Tcp and createTcpPrinter', () => {
  const originalOs = Platform.OS;

  let mockTcp: jest.Mocked<NativeTcpManager>;
  let disconnectListeners: Array<
    (id: string, host: string, port: number) => void
  >;

  beforeEach(() => {
    Object.defineProperty(Platform, 'OS', {
      value: 'android',
      configurable: true,
    });

    disconnectListeners = [];

    mockTcp = {
      connect: jest.fn(async (host: string, opts: NativeTcpConnectOptions) => ({
        id: `${host.toLowerCase()}:${opts.port}`,
        host,
        port: opts.port,
        name: '',
        source: 'direct',
        connected: true,
      })),
      disconnect: jest.fn(async () => {}),
      getConnectedDevices: jest.fn(async () => [
        {
          id: '192.168.1.100:9100',
          host: '192.168.1.100',
          port: 9100,
          name: 'Epson Kitchen',
          source: 'mdns',
          connected: true,
        },
      ]),
      ping: jest.fn(async () => true),
      write: jest.fn(async (_id: string, data: ArrayBuffer) => data.byteLength),
      send: jest.fn(
        async (_host: string, data: ArrayBuffer) => data.byteLength
      ),
      read: jest.fn(async () => new Uint8Array([0x16]).buffer),
      startScan: jest.fn(async () => {}),
      stopScan: jest.fn(async () => {}),
      onDeviceFound: jest.fn(() => () => {}),
      onScanFinished: jest.fn(() => () => {}),
      onScanFailed: jest.fn(() => () => {}),
      onConnected: jest.fn(() => () => {}),
      onDisconnected: jest.fn(
        (cb: (id: string, host: string, port: number) => void) => {
          disconnectListeners.push(cb);
          return () => {
            disconnectListeners = disconnectListeners.filter((l) => l !== cb);
          };
        }
      ),
      onConnectionFailed: jest.fn(() => () => {}),
    } as unknown as jest.Mocked<NativeTcpManager>;

    __setTcpNativeForTests(mockTcp);
    __setEscposNativeForTests({
      init: jest.fn(() => new Uint8Array([0x1b, 0x40]).buffer),
      text: jest.fn(() => new Uint8Array([0x54, 0x43, 0x50, 0x0a]).buffer),
    } as unknown as NativeEscposEncoder);
  });

  afterEach(() => {
    __setTcpNativeForTests(null);
    __setEscposNativeForTests(null);
    Object.defineProperty(Platform, 'OS', {
      value: originalOs,
      configurable: true,
    });
  });

  it('connects, prints via createTcpPrinter, reads status, pings, and disconnects', async () => {
    expect(await Tcp.ping('192.168.1.100')).toBe(true);

    const printer = await createTcpPrinter('192.168.1.100', {
      port: 9100,
      timeoutMs: 4000,
    });

    expect(mockTcp.connect).toHaveBeenCalledWith('192.168.1.100', {
      port: 9100,
      timeoutMs: 4000,
      keepAlive: true,
      noDelay: true,
    });

    const connected = await Tcp.getConnectedDevices();
    expect(connected).toHaveLength(1);
    expect(connected[0]?.source).toBe('mdns');

    const written = await printer.print(Escpos.receipt().text('TCP'));
    expect(written).toBe(6);

    const resp = await printer.read!(500);
    expect(Array.from(resp)).toEqual([0x16]);

    await printer.disconnect();
    expect(mockTcp.disconnect).toHaveBeenCalledWith('192.168.1.100:9100');
  });

  it('sends a one-shot receipt via native Tcp.send() without touching persistent connections', async () => {
    const written = await Tcp.send(
      '192.168.1.105',
      Escpos.receipt().text('TCP'),
      { port: 9100, timeoutMs: 3000 }
    );

    expect(written).toBe(6);
    expect(mockTcp.send).toHaveBeenCalledWith(
      '192.168.1.105',
      expect.any(ArrayBuffer),
      {
        port: 9100,
        timeoutMs: 3000,
        keepAlive: true,
        noDelay: true,
      },
      {
        chunkSize: 4096,
        delayMs: 0,
      }
    );
    expect(mockTcp.connect).not.toHaveBeenCalled();
    expect(mockTcp.disconnect).not.toHaveBeenCalled();
  });

  it('supports multiple independent TCP printers simultaneously', async () => {
    const cashier = await createTcpPrinter('192.168.1.100');
    const kitchen = await createTcpPrinter('192.168.1.101');

    await cashier.disconnect();
    expect(mockTcp.disconnect).toHaveBeenCalledWith('192.168.1.100:9100');

    // Kitchen printer remains usable after cashier disconnects
    const written = await kitchen.print(new Uint8Array([0x1b, 0x40]));
    expect(written).toBe(2);
    expect(mockTcp.write).toHaveBeenCalledWith(
      '192.168.1.101:9100',
      expect.any(ArrayBuffer),
      { chunkSize: 4096, delayMs: 0 }
    );
  });

  it('rejects writes on a stale transport after disconnect/reconnect and avoids closing the new connection', async () => {
    const stalePrinter = await createTcpPrinter('192.168.1.100');

    // Simulate native `disconnected` emitted when the connection drops or is replaced by a reconnect
    for (const cb of disconnectListeners) {
      cb('192.168.1.100:9100', '192.168.1.100', 9100);
    }

    await expect(
      stalePrinter.print(new Uint8Array([0x1b, 0x40]))
    ).rejects.toMatchObject({ code: 'DISCONNECTED' });

    await expect(stalePrinter.read!(200)).rejects.toMatchObject({
      code: 'DISCONNECTED',
    });

    // Calling disconnect() on the stale transport must be a safe no-op
    await stalePrinter.disconnect();
    expect(mockTcp.disconnect).not.toHaveBeenCalled();
  });

  it('validates host, port, timeouts, integers, subnetPrefix, scan flags, and unknown events client-side', async () => {
    await expect(Tcp.connect('   ')).rejects.toMatchObject({
      code: 'INVALID_ARGUMENT',
    });
    await expect(
      Tcp.connect('192.168.1.100', { port: 70000 })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(
      Tcp.connect('192.168.1.100', { port: 9100.5 })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(
      Tcp.connect('192.168.1.100', { timeoutMs: -1 })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(
      Tcp.connect('192.168.1.100', { timeoutMs: 1500.5 })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(
      Tcp.write('192.168.1.100:9100', new Uint8Array([0x1b]), {
        chunkSize: 12.5,
      })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(Tcp.read('192.168.1.100:9100', 500.5)).rejects.toMatchObject({
      code: 'INVALID_ARGUMENT',
    });
    await expect(
      Tcp.startScan({ useMdns: false, useSubnetScan: false })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(Tcp.startScan({ ports: [9100, 70000] })).rejects.toMatchObject(
      { code: 'INVALID_ARGUMENT' }
    );
    await expect(
      Tcp.startScan({ subnetPrefix: '192.168' })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(
      Tcp.startScan({ subnetPrefix: '192.168.256' })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });

    await Tcp.startScan({
      ports: [9100, 9101, 9100, 9102],
      subnetPrefix: ' 192.168.01 ',
    });
    expect(mockTcp.startScan).toHaveBeenCalledWith({
      ports: [9100, 9101, 9102],
      timeoutMs: 0,
      probeTimeoutMs: 300,
      useMdns: true,
      useSubnetScan: true,
      subnetPrefix: '192.168.1',
    });

    expect(() =>
      // @ts-expect-error testing runtime guard for unknown event
      Tcp.on('unknownEvent', () => {})
    ).toThrow(EscposError);
  });

  it('supports iOS as well as Android, and throws UNSUPPORTED_PLATFORM on unsupported platforms', async () => {
    Object.defineProperty(Platform, 'OS', {
      value: 'ios',
      configurable: true,
    });

    expect(Tcp.isSupported()).toBe(true);
    const dev = await Tcp.connect('192.168.1.100');
    expect(dev.id).toBe('192.168.1.100:9100');
    expect(mockTcp.connect).toHaveBeenCalledTimes(1);

    Object.defineProperty(Platform, 'OS', {
      value: 'web',
      configurable: true,
    });

    expect(Tcp.isSupported()).toBe(false);
    await expect(Tcp.connect('192.168.1.100')).rejects.toMatchObject({
      code: 'UNSUPPORTED_PLATFORM',
    });
  });

  it('maps iOS Local Network permission denial (-65570) to PERMISSION_DENIED in mapTcpScanError', () => {
    const permErr = mapTcpScanError(-65570, 'Local network permission denied');
    expect(permErr).toBeInstanceOf(EscposError);
    expect(permErr.code).toBe('PERMISSION_DENIED');
    expect(permErr.message).toBe('Local network permission denied');

    const otherErr = mapTcpScanError(-1, 'mDNS discovery failed');
    expect(otherErr.code).toBe('INTERNAL_ERROR');
    expect(otherErr.message).toBe('mDNS discovery failed (code=-1)');
  });
});
