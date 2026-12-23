# React Hooks

[← TSC Labels](./tsc-labels.md) · [Docs Hub](./README.md) · [Next: API Reference →](./api-reference.md)

---

Optional React hooks are exported from the `@vioku/react-native-escpos/react` subpath so components do not need manual `useEffect` event subscription and cleanup boilerplate.

## Available Hooks

| Hook | Return Type | Purpose |
| --- | --- | --- |
| `useBluetoothState()` | `BluetoothStateResult` | Tracks `supported`, `enabled`, `loading`; subscribes to `bluetoothStateChanged`; exposes `refresh()`, `requestEnable()`, `requestPermissions()`. |
| `useBluetoothScan()` | `BluetoothScanResult` | Tracks `pairedDevices`, deduplicated `devices`, `scanning`, `error`; subscribes to `deviceFound` & `discoveryFinished`; exposes `startScan()`, `stopScan()`, `refreshPaired()`. |
| `usePrinter()` | `PrinterHookResult` | Tracks `device`, `connected`, `connecting`, `printing`, `error`; subscribes to `connected` & `disconnected`; exposes `connect()`, `disconnect()`, `print()`. |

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

---

[← TSC Labels](./tsc-labels.md) · [Docs Hub](./README.md) · [Next: API Reference →](./api-reference.md)
