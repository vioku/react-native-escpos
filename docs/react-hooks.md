# React Hooks

[← TSC Labels](./tsc-labels.md) · [Docs Hub](./README.md) · [Next: API Reference →](./api-reference.md)

---

Optional React hooks are exported from the `@vioku/react-native-escpos/react` subpath so components don't need manual `useEffect` event subscription/cleanup boilerplate.

## Available Hooks

- **`useBluetoothState()`** — tracks hardware support & enabled state, subscribes to `bluetoothStateChanged`, exposes `requestPermissions()` and `requestEnable()`.
- **`useBluetoothScan()`** — manages paired devices and deduplicated discovered devices with `startScan()`, `stopScan()`, and `refreshPaired()`.
- **`usePrinter()`** — manages active connected device, `connecting`/`printing` loading states, `error`, `connect()`, `disconnect()`, and `print()`.

## Example Screen

```tsx
import { useCallback } from 'react';
import { Button, FlatList, Text, View } from 'react-native';
import { Escpos } from '@vioku/react-native-escpos';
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
    if (!ok) return;
    if (!bt.enabled && !(await bt.requestEnable())) return;
    await scan.refreshPaired();
    await scan.startScan();
  }, [bt, scan]);

  const onPrint = useCallback(async () => {
    const receipt = Escpos.receipt({ paper: 58 })
      .text('TOKO MAJU', { align: 'center', bold: true, size: [2, 2] })
      .hr('=')
      .row('Kopi Susu x2', 'Rp 36.000')
      .cut();

    await printer.print(receipt, { chunkSize: 512, delayMs: 10 });
  }, [printer]);

  return (
    <View>
      <Text>Bluetooth: {bt.enabled ? 'ON' : 'OFF'}</Text>
      <Button
        title={scan.scanning ? 'Scanning...' : 'Scan Printers'}
        onPress={onScan}
      />

      {printer.connected && (
        <Button
          title={printer.printing ? 'Printing...' : 'Print Receipt'}
          onPress={onPrint}
          disabled={printer.printing}
        />
      )}

      <FlatList
        data={[...scan.pairedDevices, ...scan.devices]}
        keyExtractor={(d) => d.address}
        renderItem={({ item }) => (
          <Button
            title={`${item.name || 'Printer'} (${item.address})`}
            onPress={() => printer.connect(item.address)}
          />
        )}
      />
    </View>
  );
}
```

---

[← TSC Labels](./tsc-labels.md) · [Docs Hub](./README.md) · [Next: API Reference →](./api-reference.md)
