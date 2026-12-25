# React Hooks

[← TSC Labels](./tsc-labels.md) · [Docs Hub](./README.md) · [Next: API Reference →](./api-reference.md)

---

Optional React hooks are exported from the `@vioku/react-native-escpos/react` subpath so components do not need manual `useEffect` event subscription and cleanup boilerplate.

## Available Hooks

| Hook | Return Type | Purpose |
| --- | --- | --- |
| `useBluetoothState()` | `BluetoothStateResult` | Tracks `supported`, `enabled`, `loading`; subscribes to `bluetoothStateChanged`; exposes `refresh()`, `requestEnable()`, `requestPermissions()`. |
| `useBluetoothScan()` | `BluetoothScanResult` | Tracks Classic SPP `pairedDevices`, deduplicated `devices`, `scanning`, `error`; subscribes to `deviceFound` & `discoveryFinished`; exposes `startScan()`, `stopScan()`, `refreshPaired()`. |
| `usePrinter()` | `PrinterHookResult` | Manages active Classic SPP connection (`device`, `connected`, `connecting`, `printing`, `error`, `connect()`, `disconnect()`, `print()`). |
| `useBleScan()` | `BleScanResult` | Tracks deduplicated BLE `devices` (with `rssi`), `scanning`, `error`; subscribes to `deviceFound`, `scanFinished`, & `scanFailed`; exposes `startScan(options?)`, `stopScan()`. |
| `useBlePrinter()` | `BlePrinterHookResult` | Manages active BLE GATT connection (`device`, `connected`, `connecting`, `printing`, `error`, `connect(address, options?)`, `disconnect()`, `print()`). |
| `useTcpScan()` | `TcpScanResult` | Tracks deduplicated LAN `devices` (mDNS + multi-port `/24` subnet), `scanning`, `error`; subscribes to `deviceFound`, `scanFinished`, & `scanFailed`; exposes `startScan(options?)`, `stopScan()`. |
| `useTcpPrinter()` | `TcpPrinterHookResult` | Manages a single Wi-Fi / LAN TCP printer (`device`, `connected`, `connecting`, `printing`, `error`, `connect()`, `disconnect()`, `print()`, one-shot `send()`, `ping()`). For multi-printer workflows, use `Tcp` / `createTcpPrinter()` directly. |
| `useUsbDevices(options?)` | `UsbDevicesResult` | Lists attached Android USB / OTG printers (`supported`, `devices`, `loading`, `error`, `refresh()`) and auto-refreshes on `deviceAttached` / `deviceDetached`. |
| `useUsbPrinter()` | `UsbPrinterHookResult` | Manages a single USB / OTG printer (`device`, `connected`, `connecting`, `printing`, `error`, `connect(deviceId, options?)`, `disconnect()`, `print()`). Syncs existing connection on mount. |

## Example Screen

```tsx
import { useCallback } from 'react';
import { Alert, Button, FlatList, Text, View } from 'react-native';
import { Escpos, EscposError } from '@vioku/react-native-escpos';
import {
  useBluetoothScan,
  useBluetoothState,
  usePrinter,
} from '@vioku/react-native-escpos/react';

export function PrinterScreen() {
  const bt = useBluetoothState();
  const scan = useBluetoothScan();
  const printer = usePrinter();

  const onScan = useCallback(async () => {
    const ok = await bt.requestPermissions();
    if (!ok) {
      return;
    }
    if (!bt.enabled && !(await bt.requestEnable())) {
      return;
    }
    await scan.refreshPaired();
    await scan.startScan();
  }, [bt, scan]);

  const onConnect = useCallback(
    async (address: string) => {
      try {
        await scan.stopScan();
        await printer.connect(address, { timeoutMs: 8000 });
      } catch (err) {
        const message =
          err instanceof EscposError ? `[${err.code}] ${err.message}` : String(err);
        Alert.alert('Connect Failed', message);
      }
    },
    [printer, scan]
  );

  const onPrint = useCallback(async () => {
    try {
      const receipt = Escpos.receipt({ paper: 58 })
        .text('TOKO MAJU', { align: 'center', bold: true, size: [2, 2] })
        .hr('=')
        .row('Kopi Susu x2', 'Rp 36.000')
        .cut();

      await printer.print(receipt, { chunkSize: 512, delayMs: 10 });
    } catch (err) {
      const message =
        err instanceof EscposError ? `[${err.code}] ${err.message}` : String(err);
      Alert.alert('Print Failed', message);
    }
  }, [printer]);

  return (
    <View>
      <Text>Bluetooth: {bt.enabled ? 'ON' : 'OFF'}</Text>
      <Button
        title={scan.scanning ? 'Scanning...' : 'Scan Printers'}
        onPress={onScan}
      />

      {printer.connected && (
        <>
          <Button
            title={printer.printing ? 'Printing...' : 'Print Receipt'}
            onPress={onPrint}
            disabled={printer.printing}
          />
          <Button
            title="Disconnect"
            onPress={() => printer.disconnect().catch(() => {})}
          />
        </>
      )}

      <FlatList
        data={[...scan.pairedDevices, ...scan.devices]}
        keyExtractor={(d) => d.address}
        renderItem={({ item }) => (
          <Button
            title={`${item.name || 'Printer'} (${item.address})`}
            onPress={() => onConnect(item.address)}
          />
        )}
      />
    </View>
  );
}
```

## Using BLE Hooks (`useBleScan` & `useBlePrinter`)

For BLE printers, swap `useBluetoothScan` and `usePrinter` for `useBleScan` and `useBlePrinter` — `useBluetoothState` still tracks Bluetooth permissions and adapter state for both Classic and BLE:

```tsx
import { useBlePrinter, useBleScan, useBluetoothState } from '@vioku/react-native-escpos/react';

const bt = useBluetoothState();
const bleScan = useBleScan();
const blePrinter = useBlePrinter();

// Start BLE scan (auto-stops after 10s)
await bt.requestPermissions();
await bleScan.startScan({ timeoutMs: 10_000 });

// Connect & print
await blePrinter.connect(device.address, { timeoutMs: 10_000 });
await blePrinter.print(receipt, { delayMs: 5 });
```

## Using Wi-Fi / TCP Hooks (`useTcpScan` & `useTcpPrinter`)

No Bluetooth permissions are needed for LAN/Wi-Fi printing:

```tsx
import { useTcpPrinter, useTcpScan } from '@vioku/react-native-escpos/react';

const tcpScan = useTcpScan();
const tcpPrinter = useTcpPrinter();

// Discover LAN printers across ports 9100–9102 (mDNS + /24 subnet)
await tcpScan.startScan({ ports: [9100, 9101, 9102] });

// One-shot print (connect -> write -> close; recommended for port 9100)
await tcpPrinter.send('192.168.1.100', receipt, { port: 9100 });
```

## Using USB / OTG Hooks (`useUsbDevices` & `useUsbPrinter`)

```tsx
import { useUsbDevices, useUsbPrinter } from '@vioku/react-native-escpos/react';

const usb = useUsbDevices(); // auto-refreshes on USB attach/detach
const usbPrinter = useUsbPrinter();

if (usb.devices[0]) {
  await usbPrinter.connect(usb.devices[0].id); // auto-requests USB permission
  await usbPrinter.print(receipt);
}
```

---

[← TSC Labels](./tsc-labels.md) · [Docs Hub](./README.md) · [Next: API Reference →](./api-reference.md)
