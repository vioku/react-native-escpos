import {
  afterEach,
  beforeEach,
  describe,
  expect,
  it,
  jest,
} from '@jest/globals';
import { Platform } from 'react-native';
import { Bluetooth, __setBluetoothNativeForTests } from '../bluetooth';
import type { BluetoothManager as NativeBluetoothManager } from '../bluetooth/BluetoothManager.nitro';
import { Escpos, __setEscposNativeForTests } from '../escpos';
import type { EscposEncoder as NativeEscposEncoder } from '../escpos/EscposEncoder.nitro';
import { createPrinter } from '../printer';
import type { PrinterTransport } from '../transport';

describe('createPrinter with MockTransport', () => {
  const originalOs = Platform.OS;

  beforeEach(() => {
    Object.defineProperty(Platform, 'OS', {
      value: 'android',
      configurable: true,
    });
    __setEscposNativeForTests({
      init: jest.fn(() => new Uint8Array([0x1b, 0x40]).buffer),
      text: jest.fn(() => new Uint8Array([0x48, 0x49, 0x0a]).buffer),
    } as unknown as NativeEscposEncoder);
  });

  afterEach(() => {
    __setEscposNativeForTests(null);
    Object.defineProperty(Platform, 'OS', {
      value: originalOs,
      configurable: true,
    });
  });

  it('prints both raw Uint8Array and ReceiptBuilder via PrinterTransport', async () => {
    const written: Uint8Array[] = [];
    const transport: PrinterTransport = {
      write: jest.fn(async (data: Uint8Array) => {
        written.push(data);
        return data.byteLength;
      }),
      disconnect: jest.fn(async () => {}),
    };

    const printer = createPrinter(transport, { chunkSize: 256, delayMs: 5 });

    const count1 = await printer.print(new Uint8Array([1, 2, 3]));
    expect(count1).toBe(3);

    const receipt = Escpos.receipt().text('HI');
    const count2 = await printer.print(receipt);
    expect(count2).toBe(5);
    expect(written).toHaveLength(2);
    expect(Array.from(written[1]!)).toEqual([0x1b, 0x40, 0x48, 0x49, 0x0a]);

    await printer.disconnect();
    expect(transport.disconnect).toHaveBeenCalledTimes(1);
  });

  it('validates Bluetooth SPP address and numeric options consistently', async () => {
    const mockBt = {
      connect: jest.fn(async (address: string) => ({
        name: 'SPP',
        address,
        bonded: true,
        connected: true,
      })),
      unpair: jest.fn(async () => {}),
      write: jest.fn(async (data: ArrayBuffer) => data.byteLength),
      read: jest.fn(async () => new Uint8Array([0x12]).buffer),
    } as unknown as NativeBluetoothManager;
    __setBluetoothNativeForTests(mockBt);

    try {
      await expect(Bluetooth.connect('   ')).rejects.toMatchObject({
        code: 'INVALID_ARGUMENT',
      });
      await expect(
        Bluetooth.connect('AA:BB:CC:DD:EE:FF', { timeoutMs: -1 })
      ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
      await expect(
        Bluetooth.connect('AA:BB:CC:DD:EE:FF', { timeoutMs: 12.5 })
      ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
      await expect(
        Bluetooth.write(new Uint8Array([1]), { chunkSize: -5 })
      ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
      await expect(
        Bluetooth.write(new Uint8Array([1]), { delayMs: 60_001 })
      ).rejects.toMatchObject({ code: 'INVALID_ARGUMENT' });
      await expect(Bluetooth.read(1.5)).rejects.toMatchObject({
        code: 'INVALID_ARGUMENT',
      });
      await expect(Bluetooth.unpair(' ')).rejects.toMatchObject({
        code: 'INVALID_ARGUMENT',
      });
    } finally {
      __setBluetoothNativeForTests(null);
    }
  });
});
