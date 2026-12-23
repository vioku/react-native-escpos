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

describe('Ble and createBlePrinter', () => {
  const originalOs = Platform.OS;

  let mockBle: jest.Mocked<NativeBleManager>;

  beforeEach(() => {
    Object.defineProperty(Platform, 'OS', {
      value: 'android',
      configurable: true,
    });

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
      onDisconnected: jest.fn(() => () => {}),
      onConnectionFailed: jest.fn(() => () => {}),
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

  it('throws INVALID_ARGUMENT on unknown Ble.on event', () => {
    expect(() =>
      // @ts-expect-error testing runtime guard for unknown event
      Ble.on('unknownEvent', () => {})
    ).toThrow(EscposError);
  });

  it('returns false for isSupported/hasPermissions and throws UNSUPPORTED_PLATFORM on non-Android', async () => {
    Object.defineProperty(Platform, 'OS', {
      value: 'ios',
      configurable: true,
    });

    expect(Ble.isSupported()).toBe(false);
    expect(Ble.hasPermissions()).toBe(false);

    await expect(Ble.connect('AA:BB:CC:DD:EE:FF')).rejects.toMatchObject({
      code: 'UNSUPPORTED_PLATFORM',
    });
  });
});
