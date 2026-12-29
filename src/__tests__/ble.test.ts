import {
  afterEach,
  beforeEach,
  describe,
  expect,
  it,
  jest,
} from '@jest/globals';
import { Platform } from 'react-native';
import { Ble, __setBleNativeForTests } from '../ble';
import type { BleManager as NativeBleManager } from '../ble/BleManager.nitro';
import { EscposError } from '../errors';
import { Escpos, __setEscposNativeForTests } from '../escpos';
import type { EscposEncoder as NativeEscposEncoder } from '../escpos/EscposEncoder.nitro';
import { createBlePrinter } from '../printer';
import { mapBleScanError } from '../react';

describe('Ble and createBlePrinter', () => {
  const originalOs = Platform.OS;

  let mockBle: jest.Mocked<NativeBleManager>;
  let disconnectListeners: Array<(address: string) => void>;
  let stateListeners: Array<(enabled: boolean) => void>;

  beforeEach(() => {
    Object.defineProperty(Platform, 'OS', {
      value: 'android',
      configurable: true,
    });

    disconnectListeners = [];
    stateListeners = [];

    mockBle = {
      isSupported: jest.fn(() => true),
      isEnabled: jest.fn(async () => true),
      hasPermissions: jest.fn(() => true),
      requestPermissions: jest.fn(async () => true),
      startScan: jest.fn(async () => {}),
      stopScan: jest.fn(async () => {}),
      connect: jest.fn(async (address: string) => ({
        name: 'Iware C-58BT',
        address,
        rssi: -52,
        connected: true,
      })),
      disconnect: jest.fn(async () => {}),
      getConnectedDevice: jest.fn(async () => null),
      getNegotiatedMtu: jest.fn(() => 247),
      write: jest.fn(async (data: ArrayBuffer) => data.byteLength),
      read: jest.fn(async () => new Uint8Array([0x12]).buffer),
      onDeviceFound: jest.fn(() => () => {}),
      onScanFinished: jest.fn(() => () => {}),
      onScanFailed: jest.fn(() => () => {}),
      onConnected: jest.fn(() => () => {}),
      onDisconnected: jest.fn((cb: (address: string) => void) => {
        disconnectListeners.push(cb);
        return () => {
          disconnectListeners = disconnectListeners.filter((l) => l !== cb);
        };
      }),
      onConnectionFailed: jest.fn(() => () => {}),
      onBluetoothStateChanged: jest.fn((cb: (enabled: boolean) => void) => {
        stateListeners.push(cb);
        return () => {
          stateListeners = stateListeners.filter((l) => l !== cb);
        };
      }),
    } as unknown as jest.Mocked<NativeBleManager>;

    __setBleNativeForTests(mockBle);
    __setEscposNativeForTests({
      init: jest.fn(() => new Uint8Array([0x1b, 0x40]).buffer),
      text: jest.fn(() => new Uint8Array([0x42, 0x4c, 0x45, 0x0a]).buffer),
    } as unknown as NativeEscposEncoder);
  });

  afterEach(() => {
    __setBleNativeForTests(null);
    __setEscposNativeForTests(null);
    Object.defineProperty(Platform, 'OS', {
      value: originalOs,
      configurable: true,
    });
  });

  it('connects, prints via createBlePrinter, reads status, and disconnects', async () => {
    const printer = await createBlePrinter('AA:BB:CC:DD:EE:FF', {
      timeoutMs: 8000,
      mtu: 512,
    });

    expect(mockBle.connect).toHaveBeenCalledWith('AA:BB:CC:DD:EE:FF', {
      timeoutMs: 8000,
      serviceUuid: '',
      writeCharacteristicUuid: '',
      notifyCharacteristicUuid: '',
      mtu: 512,
      autoRetry: true,
    });
    expect(Ble.getNegotiatedMtu()).toBe(247);

    const written = await printer.print(Escpos.receipt().text('BLE'));
    expect(written).toBe(6);

    const resp = await printer.read!(500);
    expect(Array.from(resp)).toEqual([0x12]);

    await printer.disconnect();
    expect(mockBle.disconnect).toHaveBeenCalledTimes(1);
  });

  it('supports iOS natively including bluetoothStateChanged and requestEnable', async () => {
    Object.defineProperty(Platform, 'OS', {
      value: 'ios',
      configurable: true,
    });

    expect(Ble.isSupported()).toBe(true);
    expect(Ble.hasPermissions()).toBe(true);
    expect(await Ble.requestEnable()).toBe(true);
    expect(mockBle.isEnabled).toHaveBeenCalledTimes(1);

    const states: boolean[] = [];
    const unsub = Ble.on('bluetoothStateChanged', ({ enabled }) => {
      states.push(enabled);
    });
    for (const cb of stateListeners) {
      cb(false);
      cb(true);
    }
    unsub();
    expect(states).toEqual([false, true]);

    const uuid = '550E8400-E29B-41D4-A716-446655440000';
    const dev = await Ble.connect(uuid, {
      serviceUuid: '18F0',
      writeCharacteristicUuid: '2AF1',
      notifyCharacteristicUuid: '00002AF0',
    });
    expect(dev.address).toBe(uuid);
    expect(mockBle.connect).toHaveBeenCalledWith(uuid, {
      timeoutMs: 10000,
      serviceUuid: '000018f0-0000-1000-8000-00805f9b34fb',
      writeCharacteristicUuid: '00002af1-0000-1000-8000-00805f9b34fb',
      notifyCharacteristicUuid: '00002af0-0000-1000-8000-00805f9b34fb',
      mtu: 512,
      autoRetry: true,
    });
  });

  it('rejects writes on a stale transport after native disconnect', async () => {
    const printer = await createBlePrinter('AA:BB:CC:DD:EE:FF');

    for (const cb of disconnectListeners) {
      cb('AA:BB:CC:DD:EE:FF');
    }

    await expect(
      printer.print(new Uint8Array([0x1b, 0x40]))
    ).rejects.toMatchObject({ code: 'DISCONNECTED' });

    await expect(printer.read!(200)).rejects.toMatchObject({
      code: 'DISCONNECTED',
    });

    // Safe no-op on already closed transport
    await printer.disconnect();
    expect(mockBle.disconnect).not.toHaveBeenCalled();
  });

  it('validates address, UUIDs, MTU, and integer timeouts/write options', async () => {
    await expect(Ble.connect('   ')).rejects.toMatchObject({
      code: 'INVALID_ARGUMENT',
    });
    await expect(
      Ble.connect('AA:BB:CC:DD:EE:FF', { serviceUuid: 'not-a-uuid' })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(
      Ble.connect('AA:BB:CC:DD:EE:FF', { mtu: 10 })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(
      Ble.connect('AA:BB:CC:DD:EE:FF', { timeoutMs: 1500.5 })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(
      Ble.startScan({ serviceUuids: ['ZZZZ'] })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(
      Ble.write(new Uint8Array([0x1b]), { chunkSize: 12.5 })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(Ble.read(250.5)).rejects.toMatchObject({
      code: 'INVALID_ARGUMENT',
    });

    // Expands 16-bit and 32-bit UUID filters to canonical 128-bit form for Android/iOS parity
    await Ble.startScan({
      timeoutMs: 5000,
      serviceUuids: [
        '18F0',
        '0000FFF0',
        '49535343-FE7D-4AE5-8FA9-9FAFD205E455',
      ],
    });
    expect(mockBle.startScan).toHaveBeenCalledWith({
      timeoutMs: 5000,
      serviceUuids: [
        '000018f0-0000-1000-8000-00805f9b34fb',
        '0000fff0-0000-1000-8000-00805f9b34fb',
        '49535343-fe7d-4ae5-8fa9-9fafd205e455',
      ],
    });
  });

  it('maps BLE scan error codes to structured EscposError codes', () => {
    expect(mapBleScanError(-2, 'Permission revoked')).toMatchObject({
      code: 'PERMISSION_DENIED',
    });
    expect(mapBleScanError(-1, 'Bluetooth off')).toMatchObject({
      code: 'BLUETOOTH_DISABLED',
    });
    expect(mapBleScanError(4, 'Scanner error')).toMatchObject({
      code: 'INTERNAL_ERROR',
    });
  });

  it('throws INVALID_ARGUMENT on unknown Ble.on event', () => {
    expect(() =>
      // @ts-expect-error testing runtime guard for unknown event
      Ble.on('unknownEvent', () => {})
    ).toThrow(EscposError);
  });

  it('returns false for isSupported/hasPermissions and throws UNSUPPORTED_PLATFORM on unsupported platforms', async () => {
    Object.defineProperty(Platform, 'OS', {
      value: 'web',
      configurable: true,
    });

    expect(Ble.isSupported()).toBe(false);
    expect(Ble.hasPermissions()).toBe(false);

    await expect(Ble.connect('AA:BB:CC:DD:EE:FF')).rejects.toMatchObject({
      code: 'UNSUPPORTED_PLATFORM',
    });
  });
});
