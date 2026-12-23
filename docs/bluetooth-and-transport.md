# Bluetooth & Transports

[← Multilingual & Images](./multilingual-and-images.md) · [Docs Hub](./README.md) · [Next: TSC Labels →](./tsc-labels.md)

---

## Scanning & Paired Devices

```ts
import { Bluetooth } from '@vioku/react-native-escpos';

async function scanForPrinters(): Promise<() => Promise<void>> {
  // 1. Check & request permissions (API 24–36)
  const granted = await Bluetooth.requestPermissions();
  if (!granted) {
    throw new Error('Bluetooth permission denied');
  }

  // 2. Prompt user to turn on Bluetooth if disabled
  if (!(await Bluetooth.isEnabled())) {
    const enabled = await Bluetooth.requestEnable();
    if (!enabled) {
      throw new Error('Bluetooth is disabled');
    }
  }

  // 3. List already-paired Bluetooth devices
  const paired = await Bluetooth.getPairedDevices();
  console.log('Paired devices:', paired);

  // 4. Listen for nearby devices during discovery
  const unsubFound = Bluetooth.on('deviceFound', (device) => {
    console.log('Found:', device.name, device.address);
  });
  const unsubDone = Bluetooth.on('discoveryFinished', () => {
    console.log('Discovery finished');
  });

  await Bluetooth.startDiscovery();

  // Return cleanup callback to stop discovery and remove listeners
  return async () => {
    await Bluetooth.stopDiscovery();
    unsubFound();
    unsubDone();
  };
}
```

---

## Printer Lifecycle: Connect, Print & Disconnect

Budget thermal printers frequently drop bytes when flooded with large raster payloads or hang during `BluetoothSocket.connect()`. Built-in safeguards handle timeouts, RFCOMM fallback, and serialized chunked writes.

Always disconnect inside `finally` (or manage a long-lived connection via [`usePrinter()`](./react-hooks.md)) to avoid leaking an open SPP socket:

```ts
import {
  Escpos,
  EscposError,
  createBluetoothPrinter,
} from '@vioku/react-native-escpos';

async function printOrder(macAddress: string): Promise<void> {
  const printer = await createBluetoothPrinter(macAddress, {
    timeoutMs: 8000,   // prevents Android's 12s+ connect hang
    insecure: false,   // try secure RFCOMM first
    autoRetry: true,   // fallback to insecure RFCOMM if secure fails (stops immediately on timeout)
    write: {
      chunkSize: 512,  // chunk large payloads (e.g. images) to avoid printer buffer overflow
      delayMs: 10,     // optional inter-chunk pause in ms
    },
  });

  try {
    // Serialized write queue in Kotlin guarantees concurrent calls never interleave
    const receipt = Escpos.receipt({ paper: 58 })
      .text('Order #1', { bold: true })
      .cut();

    await printer.print(receipt);
  } catch (err) {
    if (err instanceof EscposError) {
      console.error(`[${err.code}] ${err.message}`);
    }
    throw err;
  } finally {
    await printer.disconnect();
  }
}
```

### Checking Active Connection & Unpairing

```ts
import { Bluetooth } from '@vioku/react-native-escpos';

// Check the currently connected SPP device (or null if disconnected)
const active = await Bluetooth.getConnectedDevice();

// Remove Android bonding for a paired device MAC address
await Bluetooth.unpair('66:22:33:44:55:66');
```

---

## Connection & State Events

Every `Bluetooth.on(...)` call returns an unsubscribe function. Always call the returned function when unmounting or cleaning up:

```ts
import { Bluetooth } from '@vioku/react-native-escpos';

const unsubConnected = Bluetooth.on('connected', (device) => {
  console.log('Connected:', device.address);
});
const unsubDisconnected = Bluetooth.on('disconnected', ({ address }) => {
  console.log('Disconnected:', address);
});
const unsubFailed = Bluetooth.on('connectionFailed', ({ address, reason }) => {
  console.warn('Failed:', address, reason);
});
const unsubState = Bluetooth.on('bluetoothStateChanged', ({ enabled }) => {
  console.log('Bluetooth enabled:', enabled);
});

// Later, clean up listeners:
unsubConnected();
unsubDisconnected();
unsubFailed();
unsubState();
```

---

## Two-Way Printer Status (`DLE EOT`)

For printers that support real-time status queries over SPP:

```ts
import { Bluetooth, Escpos } from '@vioku/react-native-escpos';

await Bluetooth.write(Escpos.status('paperRoll'));
const response = await Bluetooth.read(1000); // timeoutMs
if (response.length > 0) {
  const statusByte = response[0]!;
  const paperOut = (statusByte & 0x60) === 0x60;
  console.log('Paper out:', paperOut);
}
```

---

## Bluetooth Low Energy (BLE)

For dual-mode or BLE-only thermal printers, use the `Ble` namespace and `createBlePrinter()`. `Ble` shares the same Android runtime permission flow (`API 24–36`, `neverForLocation` on Android 12+) and returns the same `PrinterTransport` interface as Bluetooth Classic.

### Scanning & Connecting Over BLE

```ts
import {
  Ble,
  Escpos,
  EscposError,
  createBlePrinter,
} from '@vioku/react-native-escpos';

async function scanAndPrintBle(): Promise<void> {
  const granted = await Ble.requestPermissions();
  if (!granted) {
    throw new Error('Bluetooth permission denied');
  }
  if (!(await Ble.isEnabled())) {
    const enabled = await Ble.requestEnable();
    if (!enabled) {
      throw new Error('Bluetooth is disabled');
    }
  }

  const unsubFound = Ble.on('deviceFound', (device) => {
    console.log('BLE found:', device.name, device.address, `${device.rssi} dBm`);
  });
  const unsubFailed = Ble.on('scanFailed', ({ code, reason }) => {
    console.warn('BLE scan failed:', code, reason);
  });
  const unsubDone = Ble.on('scanFinished', () => {
    console.log('BLE scan finished');
  });

  await Ble.startScan({ timeoutMs: 10_000 });

  // Later, clean up listeners and connect to a discovered printer:
  await Ble.stopScan();
  unsubFound();
  unsubFailed();
  unsubDone();

  const printer = await createBlePrinter('AA:BB:CC:DD:EE:FF', {
    timeoutMs: 10_000,
    mtu: 512, // auto-negotiates ATT MTU; chunk size automatically caps to (mtu - 3)
    autoRetry: true, // retries once on transient Android GATT status 133
    // Optional overrides when a printer uses non-standard GATT UUIDs:
    // serviceUuid: '000018f0-0000-1000-8000-00805f9b34fb',
    // writeCharacteristicUuid: '00002af1-0000-1000-8000-00805f9b34fb',
    // notifyCharacteristicUuid: '00002af0-0000-1000-8000-00805f9b34fb',
  });

  try {
    console.log('Negotiated ATT MTU:', Ble.getNegotiatedMtu());
    const receipt = Escpos.receipt({ paper: 58 })
      .text('BLE RECEIPT', { align: 'center', bold: true })
      .cut();

    await printer.print(receipt, { delayMs: 5 });
  } catch (err) {
    if (err instanceof EscposError) {
      console.error(`[${err.code}] ${err.message}`);
    }
    throw err;
  } finally {
    await printer.disconnect();
  }
}
```

### BLE vs Bluetooth Classic Differences

- **Naming:** BLE uses `startScan` / `stopScan` / `scanFinished` / `scanFailed` (matching Android `BluetoothLeScanner`), whereas Classic uses `startDiscovery` / `stopDiscovery` / `discoveryFinished`.
- **No `unpair()` on `Ble`:** BLE thermal printers typically connect over GATT without requiring Android system bonding. If you need to remove a bonded Classic device, use `Bluetooth.unpair(address)`.
- **Shared Bluetooth adapter helpers:** `Ble.requestEnable()` and `Ble.on('bluetoothStateChanged', ...)` delegate to the same Android Bluetooth adapter manager as `Bluetooth`, avoiding duplicate system receivers.
- **Automatic GATT discovery & MTU sizing:** `BleConnection` discovers GATT services first, resolves well-known thermal printer UUIDs (`18F0`/`2AF1`, `FFF0`/`FFF2`, `49535343-...`, `E7810A71-...`, `AE30`) or falls back to the first writable characteristic, negotiates MTU, and awaits CCCD notification setup before returning. If a chunk write times out, the stalled GATT connection is closed immediately (fail-fast) so late callbacks cannot corrupt subsequent writes.
- **Two-way `Ble.read(timeoutMs)` semantics:**
  - Requires the printer to expose a `NOTIFY` or `INDICATE` characteristic (CCCD `0x2902` is enabled automatically during `connect()`).
  - Returns an empty `Uint8Array` (`length === 0`) when no notification arrives within `timeoutMs`.
  - Coalesces multi-notification responses arriving within 20 ms of each packet (up to 500 ms total).
  - Shares the same single-threaded `ioExecutor` as `Ble.write()`, so an active `read()` waiting for `timeoutMs` serializes subsequent `write()` calls until it completes.

---

## Custom `PrinterTransport`

`createPrinter(transport)` is decoupled from Bluetooth. You can plug in **Wi-Fi/TCP (port 9100)**, **USB OTG**, or a **Jest mock** without changing your receipt code:

```ts
import {
  createPrinter,
  Escpos,
  type PrinterTransport,
} from '@vioku/react-native-escpos';

// Example: In-memory mock transport for unit testing
const captured: Uint8Array[] = [];
const mockTransport: PrinterTransport = {
  async write(data) {
    captured.push(data);
    return data.byteLength;
  },
  async disconnect() {},
};

const printer = createPrinter(mockTransport);
try {
  await printer.print(Escpos.receipt().text('Test').cut());
} finally {
  await printer.disconnect();
}
```

---

[← Multilingual & Images](./multilingual-and-images.md) · [Docs Hub](./README.md) · [Next: TSC Labels →](./tsc-labels.md)
