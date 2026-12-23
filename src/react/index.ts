import { useCallback, useEffect, useState } from 'react';
import {
  Bluetooth,
  type ConnectOptions,
  type PrinterDevice,
} from '../bluetooth';
import { EscposError, toEscposError } from '../errors';
import { ReceiptBuilder } from '../escpos/receipt';
import type { WriteOptions } from '../transport';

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
