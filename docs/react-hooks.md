# React Hooks

[← TSC Labels](./tsc-labels.md) · [Docs Hub](./README.md) · [Next: API Reference →](./api-reference.md)

---

Optional React hooks are exported from the `@vioku/react-native-escpos/react` subpath so components do not need manual `useEffect` event subscription and cleanup boilerplate.

## Available Hooks

| Hook | Return Type | Purpose |
| --- | --- | --- |
| `useBleState()` | `BluetoothStateResult` | Cross-platform (Android + iOS) BLE hardware `supported`, `enabled`, `loading`, `refresh()`, `requestEnable()`, `requestPermissions()`, subscribed to `Ble.on('bluetoothStateChanged')`. |
| `useBleScan()` | `BleScanResult` | Tracks deduplicated BLE `devices` (with `rssi`), `scanning`, `error`; subscribes to `deviceFound`, `scanFinished`, & `scanFailed`; exposes `startScan(options?)`, `stopScan()`. |
| `useBlePrinter()` | `BlePrinterHookResult` | Manages active BLE GATT connection (`device`, `connected`, `connecting`, `printing`, `error`, `connect(address, options?)`, `disconnect()`, `print()`). |
| `useTcpScan()` | `TcpScanResult` | Tracks deduplicated LAN `devices` (mDNS + multi-port `/24` subnet), `scanning`, `error` (maps iOS `-65570` to `PERMISSION_DENIED`); subscribes to `deviceFound`, `scanFinished`, & `scanFailed`; exposes `startScan(options?)`, `stopScan()`. |
| `useTcpPrinter()` | `TcpPrinterHookResult` | Manages a single Wi-Fi / LAN TCP printer (`device`, `connected`, `connecting`, `printing`, `error`, `connect()`, `disconnect()`, `print()`, one-shot `send()`, `ping()`). For multi-printer workflows, use `Tcp` / `createTcpPrinter()` directly. |
| `useBluetoothState()` | `BluetoothStateResult` | Android Classic SPP `supported`, `enabled`, `loading`, `refresh()`, `requestEnable()`, `requestPermissions()`. |
| `useBluetoothScan()` | `BluetoothScanResult` | Tracks Android Classic SPP `pairedDevices`, deduplicated `devices`, `scanning`, `error`; subscribes to `deviceFound` & `discoveryFinished`; exposes `startScan()`, `stopScan()`, `refreshPaired()`. |
| `usePrinter()` | `PrinterHookResult` | Manages active Android Classic SPP connection (`device`, `connected`, `connecting`, `printing`, `error`, `connect()`, `disconnect()`, `print()`). |
| `useUsbDevices(options?)` | `UsbDevicesResult` | Lists attached Android USB / OTG printers (`supported`, `devices`, `loading`, `error`, `refresh()`) and auto-refreshes on `deviceAttached` / `deviceDetached`. |
| `useUsbPrinter()` | `UsbPrinterHookResult` | Manages a single Android USB / OTG printer (`device`, `connected`, `connecting`, `printing`, `error`, `connect(deviceId, options?)`, `disconnect()`, `print()`). Syncs existing connection on mount. |

## Example Screen (Android Bluetooth Classic / SPP)

> [!NOTE]
> `useBluetoothState`, `useBluetoothScan`, and `usePrinter` target **Android Bluetooth Classic (SPP)**. Guard calls with `Platform.OS === 'android'` or use the cross-platform BLE / TCP hooks below on iOS.

```tsx
import { useCallback } from 'react';
import { Alert, Button, FlatList, Platform, Text, View } from 'react-native';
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
    if (Platform.OS !== 'android') {
      return;
    }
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
      if (Platform.OS !== 'android') {
        return;
      }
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
    if (Platform.OS !== 'android') {
      return;
    }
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

  if (Platform.OS !== 'android') {
    return (
      <View>
        <Text>Bluetooth Classic (SPP) is Android-only. Use BLE or TCP on iOS.</Text>
      </View>
    );
  }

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

## Using BLE Hooks (`useBleState`, `useBleScan` & `useBlePrinter`)

For cross-platform BLE printers (Android & iOS), use `useBleState()` together with `useBleScan()` and `useBlePrinter()`:

```tsx
import { Button, View } from 'react-native';
import { Escpos } from '@vioku/react-native-escpos';
import {
  useBlePrinter,
  useBleScan,
  useBleState,
} from '@vioku/react-native-escpos/react';

export function BleQuickActions() {
  const ble = useBleState();
  const bleScan = useBleScan();
  const blePrinter = useBlePrinter();

  const onScan = async () => {
    if (await ble.requestPermissions()) {
      await bleScan.startScan({ timeoutMs: 10_000 });
    }
  };

  const onPrintFirst = async () => {
    const target = bleScan.devices[0];
    if (!target) {
      return;
    }
    const receipt = Escpos.receipt({ paper: 58 }).text('BLE OK').cut();
    await blePrinter.connect(target.address, { timeoutMs: 10_000 });
    await blePrinter.print(receipt, { delayMs: 5 });
  };

  return (
    <View>
      <Button title="Scan BLE" onPress={onScan} />
      <Button title="Print BLE" onPress={onPrintFirst} />
    </View>
  );
}
```

## Using Wi-Fi / TCP Hooks (`useTcpScan` & `useTcpPrinter`)

No Bluetooth permissions are needed for LAN/Wi-Fi printing (on iOS, declare `NSLocalNetworkUsageDescription` and `NSBonjourServices` in `Info.plist`):

```tsx
import { Button, View } from 'react-native';
import { Escpos } from '@vioku/react-native-escpos';
import { useTcpPrinter, useTcpScan } from '@vioku/react-native-escpos/react';

export function TcpQuickActions() {
  const tcpScan = useTcpScan();
  const tcpPrinter = useTcpPrinter();

  const onScan = async () => {
    // Discover LAN printers across ports 9100–9102 (mDNS + /24 subnet)
    await tcpScan.startScan({ ports: [9100, 9101, 9102] });
  };

  const onSend = async () => {
    const receipt = Escpos.receipt({ paper: 80 }).text('TCP OK').cut();
    // One-shot print (connect -> write -> close; recommended for port 9100)
    await tcpPrinter.send('192.168.1.100', receipt, { port: 9100 });
  };

  return (
    <View>
      <Button title="Scan LAN" onPress={onScan} />
      <Button title="Send TCP" onPress={onSend} />
    </View>
  );
}
```

## Using USB / OTG Hooks (`useUsbDevices` & `useUsbPrinter`) (Android Only)

```tsx
import { Button, Platform, Text, View } from 'react-native';
import { Escpos } from '@vioku/react-native-escpos';
import { useUsbDevices, useUsbPrinter } from '@vioku/react-native-escpos/react';

export function UsbQuickActions() {
  const usb = useUsbDevices(); // auto-refreshes on Android USB attach/detach
  const usbPrinter = useUsbPrinter();

  const onPrintUsb = async () => {
    if (Platform.OS !== 'android' || !usb.devices[0]) {
      return;
    }
    const receipt = Escpos.receipt({ paper: 80 }).text('USB OK').cut();
    await usbPrinter.connect(usb.devices[0].id); // auto-requests USB permission
    await usbPrinter.print(receipt);
  };

  if (Platform.OS !== 'android') {
    return <Text>USB Host / OTG is only supported on Android.</Text>;
  }

  return (
    <View>
      <Button title="Print USB" onPress={onPrintUsb} />
    </View>
  );
}
```

---

[← TSC Labels](./tsc-labels.md) · [Docs Hub](./README.md) · [Next: API Reference →](./api-reference.md)
