import { Ble, type BleConnectOptions } from './ble';
import { Bluetooth, type ConnectOptions } from './bluetooth';
import { ReceiptBuilder } from './escpos/receipt';
import { Tcp, type TcpConnectOptions } from './tcp';
import type { PrinterTransport, WriteOptions } from './transport';
import { Usb, type UsbConnectOptions } from './usb';

export interface Printer {
  /**
   * Writes encoded bytes (or builds and writes a `ReceiptBuilder`) to the transport.
   * Returns the total number of bytes written.
   */
  print(
    data: Uint8Array | ReceiptBuilder,
    options?: WriteOptions
  ): Promise<number>;

  /**
   * Reads raw response bytes from the transport when supported (e.g. two-way SPP status).
   */
  read?(timeoutMs?: number): Promise<Uint8Array>;

  /**
   * Closes the underlying transport connection.
   */
  disconnect(): Promise<void>;
}

/**
 * Creates a transport-agnostic `Printer` facade.
 */
export function createPrinter(
  transport: PrinterTransport,
  defaultWriteOptions?: WriteOptions
): Printer {
  const printer: Printer = {
    async print(
      data: Uint8Array | ReceiptBuilder,
      options?: WriteOptions
    ): Promise<number> {
      const payload =
        data instanceof ReceiptBuilder ? await data.build() : data;
      return transport.write(payload, {
        ...defaultWriteOptions,
        ...options,
      });
    },
    disconnect(): Promise<void> {
      return transport.disconnect();
    },
  };

  if (transport.read) {
    const readFn = transport.read.bind(transport);
    printer.read = (timeoutMs?: number) => readFn(timeoutMs);
  }

  return printer;
}

export interface BluetoothPrinterOptions extends ConnectOptions {
  write?: WriteOptions;
}

/**
 * Shorthand helper: connects to `address` over Bluetooth SPP and returns a `Printer` facade.
 */
export async function createBluetoothPrinter(
  address: string,
  options?: BluetoothPrinterOptions
): Promise<Printer> {
  const transport = await Bluetooth.transport(address, {
    timeoutMs: options?.timeoutMs,
    insecure: options?.insecure,
    autoRetry: options?.autoRetry,
  });
  return createPrinter(transport, options?.write);
}

export interface BlePrinterOptions extends BleConnectOptions {
  write?: WriteOptions;
}

/**
 * Shorthand helper: connects to `address` over BLE GATT and returns a `Printer` facade.
 */
export async function createBlePrinter(
  address: string,
  options?: BlePrinterOptions
): Promise<Printer> {
  const transport = await Ble.transport(address, {
    timeoutMs: options?.timeoutMs,
    serviceUuid: options?.serviceUuid,
    writeCharacteristicUuid: options?.writeCharacteristicUuid,
    notifyCharacteristicUuid: options?.notifyCharacteristicUuid,
    mtu: options?.mtu,
    autoRetry: options?.autoRetry,
  });
  return createPrinter(transport, options?.write);
}

export interface TcpPrinterOptions extends TcpConnectOptions {
  write?: WriteOptions;
}

/**
 * Shorthand helper: connects to `host` over TCP/IP (default port `9100`) and returns a `Printer` facade.
 */
export async function createTcpPrinter(
  host: string,
  options?: TcpPrinterOptions
): Promise<Printer> {
  const transport = await Tcp.transport(host, {
    port: options?.port,
    timeoutMs: options?.timeoutMs,
    keepAlive: options?.keepAlive,
    noDelay: options?.noDelay,
  });
  return createPrinter(transport, options?.write);
}

export interface UsbPrinterOptions extends UsbConnectOptions {
  write?: WriteOptions;
}

/**
 * Shorthand helper: connects to `deviceId` over Android USB Host / OTG and returns a `Printer` facade.
 */
export async function createUsbPrinter(
  deviceId: string,
  options?: UsbPrinterOptions
): Promise<Printer> {
  const transport = await Usb.transport(deviceId, {
    autoRequestPermission: options?.autoRequestPermission,
    permissionTimeoutMs: options?.permissionTimeoutMs,
    timeoutMs: options?.timeoutMs,
    interfaceIndex: options?.interfaceIndex,
    forceClaim: options?.forceClaim,
  });
  return createPrinter(transport, options?.write);
}
