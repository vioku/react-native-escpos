import { useCallback, useEffect, useRef, useState } from 'react';
import {
  Ble,
  type BleConnectOptions,
  type BleDevice,
  type BleScanOptions,
} from '../ble';
import {
  Bluetooth,
  type ConnectOptions,
  type PrinterDevice,
} from '../bluetooth';
import { EscposError, toEscposError } from '../errors';
import { ReceiptBuilder } from '../escpos/receipt';
import {
  Tcp,
  type TcpConnectOptions,
  type TcpDevice,
  type TcpScanOptions,
  type TcpSendOptions,
} from '../tcp';
import type { WriteOptions } from '../transport';
import {
  Usb,
  type UsbConnectOptions,
  type UsbDevice,
  type UsbListOptions,
} from '../usb';

export interface BluetoothStateResult {
  supported: boolean;
  enabled: boolean;
  loading: boolean;
  refresh: () => Promise<void>;
  requestEnable: () => Promise<boolean>;
  requestPermissions: () => Promise<boolean>;
}

/**
 * Tracks Bluetooth hardware support and enabled state with automatic listener cleanup.
 */
export function useBluetoothState(): BluetoothStateResult {
  const supported = Bluetooth.isSupported();
  const [enabled, setEnabled] = useState(false);
  const [loading, setLoading] = useState(supported);

  const refresh = useCallback(async () => {
    if (!supported) {
      setEnabled(false);
      setLoading(false);
      return;
    }
    setLoading(true);
    try {
      const state = await Bluetooth.isEnabled();
      setEnabled(state);
    } finally {
      setLoading(false);
    }
  }, [supported]);

  useEffect(() => {
    if (!supported) {
      return;
    }
    refresh().catch(() => {});
    return Bluetooth.on('bluetoothStateChanged', ({ enabled: next }) => {
      setEnabled(next);
    });
  }, [supported, refresh]);

  const requestEnable = useCallback(async () => {
    const ok = await Bluetooth.requestEnable();
    setEnabled(ok);
    return ok;
  }, []);

  const requestPermissions = useCallback(() => {
    return Bluetooth.requestPermissions();
  }, []);

  return {
    supported,
    enabled,
    loading,
    refresh,
    requestEnable,
    requestPermissions,
  };
}

export interface BluetoothScanResult {
  devices: PrinterDevice[];
  pairedDevices: PrinterDevice[];
  scanning: boolean;
  error: EscposError | null;
  startScan: () => Promise<void>;
  stopScan: () => Promise<void>;
  refreshPaired: () => Promise<void>;
}

/**
 * Manages paired device lookup and active Bluetooth discovery with deduplicated results.
 */
export function useBluetoothScan(): BluetoothScanResult {
  const [devices, setDevices] = useState<PrinterDevice[]>([]);
  const [pairedDevices, setPairedDevices] = useState<PrinterDevice[]>([]);
  const [scanning, setScanning] = useState(false);
  const [error, setError] = useState<EscposError | null>(null);

  const refreshPaired = useCallback(async () => {
    try {
      setError(null);
      const paired = await Bluetooth.getPairedDevices();
      setPairedDevices(paired);
    } catch (err) {
      setError(toEscposError(err));
    }
  }, []);

  useEffect(() => {
    if (!Bluetooth.isSupported()) {
      return;
    }
    const unsubFound = Bluetooth.on('deviceFound', (device) => {
      setDevices((prev) => {
        const idx = prev.findIndex((d) => d.address === device.address);
        if (idx >= 0) {
          const next = [...prev];
          next[idx] = device;
          return next;
        }
        return [...prev, device];
      });
    });
    const unsubFinished = Bluetooth.on('discoveryFinished', () => {
      setScanning(false);
    });

    return () => {
      unsubFound();
      unsubFinished();
    };
  }, []);

  const startScan = useCallback(async () => {
    try {
      setError(null);
      setDevices([]);
      setScanning(true);
      await Bluetooth.startDiscovery();
    } catch (err) {
      setScanning(false);
      setError(toEscposError(err));
    }
  }, []);

  const stopScan = useCallback(async () => {
    try {
      await Bluetooth.stopDiscovery();
    } finally {
      setScanning(false);
    }
  }, []);

  return {
    devices,
    pairedDevices,
    scanning,
    error,
    startScan,
    stopScan,
    refreshPaired,
  };
}

export interface PrinterHookResult {
  device: PrinterDevice | null;
  connected: boolean;
  connecting: boolean;
  printing: boolean;
  error: EscposError | null;
  connect: (address: string, options?: ConnectOptions) => Promise<void>;
  disconnect: () => Promise<void>;
  print: (
    data: Uint8Array | ReceiptBuilder,
    options?: WriteOptions
  ) => Promise<number>;
}

/**
 * Manages active Bluetooth printer connection state and printing.
 */
export function usePrinter(): PrinterHookResult {
  const [device, setDevice] = useState<PrinterDevice | null>(null);
  const [connecting, setConnecting] = useState(false);
  const [printing, setPrinting] = useState(false);
  const [error, setError] = useState<EscposError | null>(null);

  useEffect(() => {
    if (!Bluetooth.isSupported()) {
      return;
    }
    Bluetooth.getConnectedDevice()
      .then((dev) => setDevice(dev))
      .catch(() => {});

    const unsubConn = Bluetooth.on('connected', (dev) => setDevice(dev));
    const unsubDisc = Bluetooth.on('disconnected', () => setDevice(null));
    return () => {
      unsubConn();
      unsubDisc();
    };
  }, []);

  const connect = useCallback(
    async (address: string, options?: ConnectOptions) => {
      setConnecting(true);
      setError(null);
      try {
        const connectedDev = await Bluetooth.connect(address, options);
        setDevice(connectedDev);
      } catch (err) {
        const wrapped = toEscposError(err, 'CONNECTION_FAILED');
        setError(wrapped);
        throw wrapped;
      } finally {
        setConnecting(false);
      }
    },
    []
  );

  const disconnect = useCallback(async () => {
    setError(null);
    try {
      await Bluetooth.disconnect();
      setDevice(null);
    } catch (err) {
      const wrapped = toEscposError(err);
      setError(wrapped);
      throw wrapped;
    }
  }, []);

  const print = useCallback(
    async (data: Uint8Array | ReceiptBuilder, options?: WriteOptions) => {
      setPrinting(true);
      setError(null);
      try {
        const payload =
          data instanceof ReceiptBuilder ? await data.build() : data;
        return await Bluetooth.write(payload, options);
      } catch (err) {
        const wrapped = toEscposError(err, 'WRITE_FAILED');
        setError(wrapped);
        throw wrapped;
      } finally {
        setPrinting(false);
      }
    },
    []
  );

  return {
    device,
    connected: device !== null,
    connecting,
    printing,
    error,
    connect,
    disconnect,
    print,
  };
}

export interface BleScanResult {
  devices: BleDevice[];
  scanning: boolean;
  error: EscposError | null;
  startScan: (options?: BleScanOptions) => Promise<void>;
  stopScan: () => Promise<void>;
}

/**
 * Tracks BLE hardware support and enabled state across both Android and iOS
 * with automatic listener cleanup (does not depend on Android-only SPP Bluetooth).
 */
export function useBleState(): BluetoothStateResult {
  const supported = Ble.isSupported();
  const [enabled, setEnabled] = useState(false);
  const [loading, setLoading] = useState(supported);

  const refresh = useCallback(async () => {
    if (!supported) {
      setEnabled(false);
      setLoading(false);
      return;
    }
    setLoading(true);
    try {
      const state = await Ble.isEnabled();
      setEnabled(state);
    } finally {
      setLoading(false);
    }
  }, [supported]);

  useEffect(() => {
    if (!supported) {
      return;
    }
    refresh().catch(() => {});
    return Ble.on('bluetoothStateChanged', ({ enabled: next }) => {
      setEnabled(next);
    });
  }, [supported, refresh]);

  const requestEnable = useCallback(async () => {
    const ok = await Ble.requestEnable();
    setEnabled(ok);
    return ok;
  }, []);

  const requestPermissions = useCallback(() => {
    return Ble.requestPermissions();
  }, []);

  return {
    supported,
    enabled,
    loading,
    refresh,
    requestEnable,
    requestPermissions,
  };
}

/** @internal Maps a native BLE `scanFailed` event to a structured `EscposError`. */
export function mapBleScanError(code: number, reason: string): EscposError {
  if (code === -2) {
    return new EscposError('PERMISSION_DENIED', reason);
  }
  if (code === -1) {
    return new EscposError('BLUETOOTH_DISABLED', reason);
  }
  return new EscposError('INTERNAL_ERROR', `${reason} (code=${code})`);
}

/**
 * Manages active BLE scanning with deduplicated discovered devices and automatic cleanup.
 */
export function useBleScan(): BleScanResult {
  const [devices, setDevices] = useState<BleDevice[]>([]);
  const [scanning, setScanning] = useState(false);
  const [error, setError] = useState<EscposError | null>(null);

  useEffect(() => {
    if (!Ble.isSupported()) {
      return;
    }
    const unsubFound = Ble.on('deviceFound', (device) => {
      setDevices((prev) => {
        const idx = prev.findIndex((d) => d.address === device.address);
        if (idx >= 0) {
          const next = [...prev];
          next[idx] = device;
          return next;
        }
        return [...prev, device];
      });
    });
    const unsubFinished = Ble.on('scanFinished', () => {
      setScanning(false);
    });
    const unsubFailed = Ble.on('scanFailed', ({ code, reason }) => {
      setScanning(false);
      setError(mapBleScanError(code, reason));
    });

    return () => {
      unsubFound();
      unsubFinished();
      unsubFailed();
    };
  }, []);

  const startScan = useCallback(async (options?: BleScanOptions) => {
    try {
      setError(null);
      setDevices([]);
      setScanning(true);
      await Ble.startScan(options);
    } catch (err) {
      setScanning(false);
      setError(toEscposError(err));
    }
  }, []);

  const stopScan = useCallback(async () => {
    try {
      await Ble.stopScan();
    } finally {
      setScanning(false);
    }
  }, []);

  return {
    devices,
    scanning,
    error,
    startScan,
    stopScan,
  };
}

export interface BlePrinterHookResult {
  device: BleDevice | null;
  connected: boolean;
  connecting: boolean;
  printing: boolean;
  error: EscposError | null;
  connect: (address: string, options?: BleConnectOptions) => Promise<void>;
  disconnect: () => Promise<void>;
  print: (
    data: Uint8Array | ReceiptBuilder,
    options?: WriteOptions
  ) => Promise<number>;
}

/**
 * Manages active BLE printer connection state and printing.
 */
export function useBlePrinter(): BlePrinterHookResult {
  const [device, setDevice] = useState<BleDevice | null>(null);
  const [connecting, setConnecting] = useState(false);
  const [printing, setPrinting] = useState(false);
  const [error, setError] = useState<EscposError | null>(null);

  useEffect(() => {
    if (!Ble.isSupported()) {
      return;
    }
    Ble.getConnectedDevice()
      .then((dev) => setDevice(dev))
      .catch(() => {});

    const unsubConn = Ble.on('connected', (dev) => setDevice(dev));
    const unsubDisc = Ble.on('disconnected', () => setDevice(null));
    return () => {
      unsubConn();
      unsubDisc();
    };
  }, []);

  const connect = useCallback(
    async (address: string, options?: BleConnectOptions) => {
      setConnecting(true);
      setError(null);
      try {
        const connectedDev = await Ble.connect(address, options);
        setDevice(connectedDev);
      } catch (err) {
        const wrapped = toEscposError(err, 'CONNECTION_FAILED');
        setError(wrapped);
        throw wrapped;
      } finally {
        setConnecting(false);
      }
    },
    []
  );

  const disconnect = useCallback(async () => {
    setError(null);
    try {
      await Ble.disconnect();
      setDevice(null);
    } catch (err) {
      const wrapped = toEscposError(err);
      setError(wrapped);
      throw wrapped;
    }
  }, []);

  const print = useCallback(
    async (data: Uint8Array | ReceiptBuilder, options?: WriteOptions) => {
      setPrinting(true);
      setError(null);
      try {
        const payload =
          data instanceof ReceiptBuilder ? await data.build() : data;
        return await Ble.write(payload, options);
      } catch (err) {
        const wrapped = toEscposError(err, 'WRITE_FAILED');
        setError(wrapped);
        throw wrapped;
      } finally {
        setPrinting(false);
      }
    },
    []
  );

  return {
    device,
    connected: device !== null,
    connecting,
    printing,
    error,
    connect,
    disconnect,
    print,
  };
}

export interface TcpScanResult {
  devices: TcpDevice[];
  scanning: boolean;
  error: EscposError | null;
  startScan: (options?: TcpScanOptions) => Promise<void>;
  stopScan: () => Promise<void>;
}

const IOS_LOCAL_NETWORK_DENIED_CODE = -65570;

/** @internal Maps a native `scanFailed` event to a structured `EscposError`. */
export function mapTcpScanError(code: number, reason: string): EscposError {
  if (code === IOS_LOCAL_NETWORK_DENIED_CODE) {
    return new EscposError('PERMISSION_DENIED', reason);
  }
  return new EscposError('INTERNAL_ERROR', `${reason} (code=${code})`);
}

/**
 * Manages LAN thermal printer discovery (mDNS + `/24` subnet probe) with deduplicated results.
 */
export function useTcpScan(): TcpScanResult {
  const [devices, setDevices] = useState<TcpDevice[]>([]);
  const [scanning, setScanning] = useState(false);
  const [error, setError] = useState<EscposError | null>(null);

  useEffect(() => {
    if (!Tcp.isSupported()) {
      return;
    }
    const unsubFound = Tcp.on('deviceFound', (device) => {
      setDevices((prev) => {
        const idx = prev.findIndex((d) => d.id === device.id);
        if (idx >= 0) {
          const next = [...prev];
          const existing = next[idx]!;
          next[idx] = {
            ...device,
            name: device.name || existing.name,
          };
          return next;
        }
        return [...prev, device];
      });
    });
    const unsubFinished = Tcp.on('scanFinished', () => {
      setScanning(false);
    });
    const unsubFailed = Tcp.on('scanFailed', ({ code, reason }) => {
      setError(mapTcpScanError(code, reason));
    });

    return () => {
      unsubFound();
      unsubFinished();
      unsubFailed();
    };
  }, []);

  const startScan = useCallback(async (options?: TcpScanOptions) => {
    try {
      setError(null);
      setDevices([]);
      setScanning(true);
      await Tcp.startScan(options);
    } catch (err) {
      setScanning(false);
      setError(toEscposError(err));
    }
  }, []);

  const stopScan = useCallback(async () => {
    try {
      await Tcp.stopScan();
    } finally {
      setScanning(false);
    }
  }, []);

  return {
    devices,
    scanning,
    error,
    startScan,
    stopScan,
  };
}

export interface TcpPrinterHookResult {
  device: TcpDevice | null;
  connected: boolean;
  connecting: boolean;
  printing: boolean;
  error: EscposError | null;
  connect: (host: string, options?: TcpConnectOptions) => Promise<void>;
  disconnect: () => Promise<void>;
  print: (
    data: Uint8Array | ReceiptBuilder,
    options?: WriteOptions
  ) => Promise<number>;
  /** One-shot connect → write → disconnect (recommended for port-9100 printers/spoolers). */
  send: (
    host: string,
    data: Uint8Array | ReceiptBuilder,
    options?: TcpSendOptions
  ) => Promise<number>;
  ping: (host: string, options?: TcpConnectOptions) => Promise<boolean>;
}

/**
 * Manages a single TCP/IP printer connection inside a React component.
 * Scoped to the connected `device.id` so disconnecting another TCP printer does not affect this hook.
 */
export function useTcpPrinter(): TcpPrinterHookResult {
  const [device, setDevice] = useState<TcpDevice | null>(null);
  const [connecting, setConnecting] = useState(false);
  const [printing, setPrinting] = useState(false);
  const [error, setError] = useState<EscposError | null>(null);
  const activeIdRef = useRef<string | null>(null);

  useEffect(() => {
    if (!Tcp.isSupported()) {
      return;
    }
    const unsubDisc = Tcp.on('disconnected', ({ id }) => {
      if (activeIdRef.current === id) {
        activeIdRef.current = null;
        setDevice(null);
      }
    });
    return () => {
      unsubDisc();
    };
  }, []);

  const connect = useCallback(
    async (host: string, options?: TcpConnectOptions) => {
      setConnecting(true);
      setError(null);
      try {
        const previousId = activeIdRef.current;
        const connectedDev = await Tcp.connect(host, options);
        if (previousId && previousId !== connectedDev.id) {
          Tcp.disconnect(previousId).catch(() => {});
        }
        activeIdRef.current = connectedDev.id;
        setDevice(connectedDev);
      } catch (err) {
        const wrapped = toEscposError(err, 'CONNECTION_FAILED');
        setError(wrapped);
        throw wrapped;
      } finally {
        setConnecting(false);
      }
    },
    []
  );

  const disconnect = useCallback(async () => {
    setError(null);
    const id = activeIdRef.current;
    if (!id) {
      setDevice(null);
      return;
    }
    try {
      activeIdRef.current = null;
      await Tcp.disconnect(id);
      setDevice(null);
    } catch (err) {
      const wrapped = toEscposError(err);
      setError(wrapped);
      throw wrapped;
    }
  }, []);

  const print = useCallback(
    async (data: Uint8Array | ReceiptBuilder, options?: WriteOptions) => {
      const id = activeIdRef.current;
      if (!id) {
        const err = new EscposError(
          'DISCONNECTED',
          'TCP printer is not connected'
        );
        setError(err);
        throw err;
      }
      setPrinting(true);
      setError(null);
      try {
        const payload =
          data instanceof ReceiptBuilder ? await data.build() : data;
        return await Tcp.write(id, payload, options);
      } catch (err) {
        const wrapped = toEscposError(err, 'WRITE_FAILED');
        setError(wrapped);
        throw wrapped;
      } finally {
        setPrinting(false);
      }
    },
    []
  );

  const send = useCallback(
    async (
      host: string,
      data: Uint8Array | ReceiptBuilder,
      options?: TcpSendOptions
    ) => {
      setPrinting(true);
      setError(null);
      try {
        return await Tcp.send(host, data, options);
      } catch (err) {
        const wrapped = toEscposError(err, 'WRITE_FAILED');
        setError(wrapped);
        throw wrapped;
      } finally {
        setPrinting(false);
      }
    },
    []
  );

  const ping = useCallback(
    async (host: string, options?: TcpConnectOptions) => {
      try {
        return await Tcp.ping(host, options);
      } catch (err) {
        const wrapped = toEscposError(err);
        setError(wrapped);
        throw wrapped;
      }
    },
    []
  );

  return {
    device,
    connected: device !== null,
    connecting,
    printing,
    error,
    connect,
    disconnect,
    print,
    send,
    ping,
  };
}

export interface UsbDevicesResult {
  supported: boolean;
  devices: UsbDevice[];
  loading: boolean;
  error: EscposError | null;
  refresh: () => Promise<void>;
}

/**
 * Lists attached Android USB Host / OTG printers and automatically refreshes on hot-plug events.
 */
export function useUsbDevices(options?: UsbListOptions): UsbDevicesResult {
  const supported = Usb.isSupported();
  const onlyPrinters = options?.onlyPrinters ?? true;
  const [devices, setDevices] = useState<UsbDevice[]>([]);
  const [loading, setLoading] = useState(supported);
  const [error, setError] = useState<EscposError | null>(null);

  const refresh = useCallback(async () => {
    if (!supported) {
      setDevices([]);
      setLoading(false);
      return;
    }
    setLoading(true);
    setError(null);
    try {
      const list = await Usb.getDevices({ onlyPrinters });
      setDevices(list);
    } catch (err) {
      setError(toEscposError(err));
    } finally {
      setLoading(false);
    }
  }, [supported, onlyPrinters]);

  useEffect(() => {
    if (!supported) {
      return;
    }
    refresh().catch(() => {});
    const unsubAttach = Usb.on('deviceAttached', () => {
      refresh().catch(() => {});
    });
    const unsubDetach = Usb.on('deviceDetached', () => {
      refresh().catch(() => {});
    });
    return () => {
      unsubAttach();
      unsubDetach();
    };
  }, [supported, refresh]);

  return {
    supported,
    devices,
    loading,
    error,
    refresh,
  };
}

export interface UsbPrinterHookResult {
  device: UsbDevice | null;
  connected: boolean;
  connecting: boolean;
  printing: boolean;
  error: EscposError | null;
  connect: (deviceId: string, options?: UsbConnectOptions) => Promise<void>;
  disconnect: () => Promise<void>;
  print: (
    data: Uint8Array | ReceiptBuilder,
    options?: WriteOptions
  ) => Promise<number>;
}

/**
 * Manages a single USB / OTG printer connection inside a React component.
 * Scoped to the connected `device.id` so unplugging another USB printer does not affect this hook.
 */
export function useUsbPrinter(): UsbPrinterHookResult {
  const [device, setDevice] = useState<UsbDevice | null>(null);
  const [connecting, setConnecting] = useState(false);
  const [printing, setPrinting] = useState(false);
  const [error, setError] = useState<EscposError | null>(null);
  const activeIdRef = useRef<string | null>(null);

  useEffect(() => {
    if (!Usb.isSupported()) {
      return;
    }
    Usb.getConnectedDevices()
      .then((list) => {
        const first = list[0];
        if (first && activeIdRef.current === null) {
          activeIdRef.current = first.id;
          setDevice(first);
        }
      })
      .catch(() => {});

    const unsubDisc = Usb.on('disconnected', ({ id }) => {
      if (activeIdRef.current === id) {
        activeIdRef.current = null;
        setDevice(null);
      }
    });
    return () => {
      unsubDisc();
    };
  }, []);

  const connect = useCallback(
    async (deviceId: string, options?: UsbConnectOptions) => {
      setConnecting(true);
      setError(null);
      try {
        const previousId = activeIdRef.current;
        const connectedDev = await Usb.connect(deviceId, options);
        if (previousId && previousId !== connectedDev.id) {
          Usb.disconnect(previousId).catch(() => {});
        }
        activeIdRef.current = connectedDev.id;
        setDevice(connectedDev);
      } catch (err) {
        const wrapped = toEscposError(err, 'CONNECTION_FAILED');
        setError(wrapped);
        throw wrapped;
      } finally {
        setConnecting(false);
      }
    },
    []
  );

  const disconnect = useCallback(async () => {
    setError(null);
    const id = activeIdRef.current;
    if (!id) {
      setDevice(null);
      return;
    }
    try {
      activeIdRef.current = null;
      await Usb.disconnect(id);
      setDevice(null);
    } catch (err) {
      const wrapped = toEscposError(err);
      setError(wrapped);
      throw wrapped;
    }
  }, []);

  const print = useCallback(
    async (data: Uint8Array | ReceiptBuilder, options?: WriteOptions) => {
      const id = activeIdRef.current;
      if (!id) {
        const err = new EscposError(
          'DISCONNECTED',
          'USB printer is not connected'
        );
        setError(err);
        throw err;
      }
      setPrinting(true);
      setError(null);
      try {
        const payload =
          data instanceof ReceiptBuilder ? await data.build() : data;
        return await Usb.write(id, payload, options);
      } catch (err) {
        const wrapped = toEscposError(err, 'WRITE_FAILED');
        setError(wrapped);
        throw wrapped;
      } finally {
        setPrinting(false);
      }
    },
    []
  );

  return {
    device,
    connected: device !== null,
    connecting,
    printing,
    error,
    connect,
    disconnect,
    print,
  };
}
