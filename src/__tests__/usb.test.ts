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
import { createUsbPrinter } from '../printer';
import { Usb, __setUsbNativeForTests } from '../usb';
import type {
  NativeUsbDevice,
  UsbManager as NativeUsbManager,
} from '../usb/UsbManager.nitro';

describe('Usb and createUsbPrinter', () => {
  const originalOs = Platform.OS;

  let mockUsb: jest.Mocked<NativeUsbManager>;
  let disconnectListeners: Array<(id: string) => void>;

  const makeDevice = (
    id: string,
    productName = 'Iware C-58BT'
  ): NativeUsbDevice => ({
    id,
    deviceId: 1002,
    vendorId: 0x0483,
    productId: 0x5743,
    productName,
    manufacturerName: 'Iware',
    serialNumber: 'SN123456',
    isPrinterClass: true,
    hasPermission: true,
    connected: true,
  });

  beforeEach(() => {
    Object.defineProperty(Platform, 'OS', {
      value: 'android',
      configurable: true,
    });

    disconnectListeners = [];

    mockUsb = {
      isSupported: jest.fn(() => true),
      getDevices: jest.fn(async () => [makeDevice('/dev/bus/usb/001/002')]),
      hasPermission: jest.fn(() => true),
      requestPermission: jest.fn(async () => true),
      connect: jest.fn(async (deviceId: string) => makeDevice(deviceId)),
      disconnect: jest.fn(async () => {}),
      getConnectedDevices: jest.fn(async () => [
        makeDevice('/dev/bus/usb/001/002'),
      ]),
      write: jest.fn(async (_id: string, data: ArrayBuffer) => data.byteLength),
      read: jest.fn(async () => new Uint8Array([0x12]).buffer),
      onDeviceAttached: jest.fn(() => () => {}),
      onDeviceDetached: jest.fn(() => () => {}),
      onConnected: jest.fn(() => () => {}),
      onDisconnected: jest.fn((cb: (id: string) => void) => {
        disconnectListeners.push(cb);
        return () => {
          disconnectListeners = disconnectListeners.filter((l) => l !== cb);
        };
      }),
      onConnectionFailed: jest.fn(() => () => {}),
    } as unknown as jest.Mocked<NativeUsbManager>;

    __setUsbNativeForTests(mockUsb);
    __setEscposNativeForTests({
      init: jest.fn(() => new Uint8Array([0x1b, 0x40]).buffer),
      text: jest.fn(() => new Uint8Array([0x55, 0x53, 0x42, 0x0a]).buffer),
    } as unknown as NativeEscposEncoder);
  });

  afterEach(() => {
    __setUsbNativeForTests(null);
    __setEscposNativeForTests(null);
    Object.defineProperty(Platform, 'OS', {
      value: originalOs,
      configurable: true,
    });
  });

  it('lists USB printers, requests permission, prints via createUsbPrinter, reads, and disconnects', async () => {
    expect(Usb.isSupported()).toBe(true);
    const devices = await Usb.getDevices();
    expect(devices).toHaveLength(1);
    expect(mockUsb.getDevices).toHaveBeenCalledWith(true);

    expect(Usb.hasPermission('/dev/bus/usb/001/002')).toBe(true);
    expect(await Usb.requestPermission('/dev/bus/usb/001/002', 15000)).toBe(
      true
    );

    const printer = await createUsbPrinter('/dev/bus/usb/001/002', {
      timeoutMs: 6000,
    });

    expect(mockUsb.connect).toHaveBeenCalledWith('/dev/bus/usb/001/002', {
      autoRequestPermission: true,
      permissionTimeoutMs: 30000,
      timeoutMs: 6000,
      interfaceIndex: -1,
      forceClaim: true,
    });

    const written = await printer.print(Escpos.receipt().text('USB'));
    expect(written).toBe(6);

    const resp = await printer.read!(500);
    expect(Array.from(resp)).toEqual([0x12]);

    await printer.disconnect();
    expect(mockUsb.disconnect).toHaveBeenCalledWith('/dev/bus/usb/001/002');
  });

  it('supports multiple USB Hub printers independently', async () => {
    const receiptPrinter = await createUsbPrinter('/dev/bus/usb/001/002');
    const labelPrinter = await createUsbPrinter('/dev/bus/usb/001/003');

    await receiptPrinter.disconnect();
    expect(mockUsb.disconnect).toHaveBeenCalledWith('/dev/bus/usb/001/002');

    const written = await labelPrinter.print(new Uint8Array([0x1b, 0x40]));
    expect(written).toBe(2);
    expect(mockUsb.write).toHaveBeenCalledWith(
      '/dev/bus/usb/001/003',
      expect.any(ArrayBuffer),
      { chunkSize: 4096, delayMs: 0 }
    );
  });

  it('rejects writes on a stale USB transport after unplug/disconnect', async () => {
    const stalePrinter = await createUsbPrinter('/dev/bus/usb/001/002');

    for (const cb of disconnectListeners) {
      cb('/dev/bus/usb/001/002');
    }

    await expect(
      stalePrinter.print(new Uint8Array([0x1b, 0x40]))
    ).rejects.toMatchObject({ code: 'DISCONNECTED' });

    await expect(stalePrinter.read!(200)).rejects.toMatchObject({
      code: 'DISCONNECTED',
    });

    await stalePrinter.disconnect();
    expect(mockUsb.disconnect).not.toHaveBeenCalled();
  });

  it('validates deviceId, interfaceIndex, timeouts, and unknown events client-side', async () => {
    await expect(Usb.connect('   ')).rejects.toMatchObject({
      code: 'INVALID_ARGUMENT',
    });
    await expect(
      Usb.connect('/dev/bus/usb/001/002', { interfaceIndex: -2 })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    await expect(
      Usb.connect('/dev/bus/usb/001/002', { timeoutMs: -1 })
    ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
    expect(() =>
      // @ts-expect-error testing runtime guard for unknown event
      Usb.on('unknownEvent', () => {})
    ).toThrow(EscposError);
  });

  it('returns false for isSupported/hasPermission and throws UNSUPPORTED_PLATFORM on non-Android', async () => {
    Object.defineProperty(Platform, 'OS', {
      value: 'ios',
      configurable: true,
    });

    expect(Usb.isSupported()).toBe(false);
    expect(Usb.hasPermission('/dev/bus/usb/001/002')).toBe(false);
    await expect(Usb.connect('/dev/bus/usb/001/002')).rejects.toMatchObject({
      code: 'UNSUPPORTED_PLATFORM',
    });
  });
});
