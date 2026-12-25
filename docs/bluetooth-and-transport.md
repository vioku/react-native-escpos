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

## Wi-Fi and LAN (TCP/IP)

For Ethernet or Wi-Fi thermal printers (raw TCP port `9100` / HP JetDirect / AppSocket) and print servers (such as PrtEasyServer or Windows raw spoolers), use the `Tcp` namespace and `createTcpPrinter()`. **No Android runtime permissions are required** (`INTERNET` and `ACCESS_NETWORK_STATE` are install-time normal permissions merged automatically).

### One-Shot Printing (`Tcp.send`) — Recommended for Port 9100

Many raw port-9100 printers and print servers buffer incoming bytes until the client closes the TCP socket (TCP `FIN` / EOF). `Tcp.send()` opens an ephemeral native socket outside the persistent connection pool, writes & flushes the payload with a bounded write watchdog, and closes the socket immediately:

```ts
import { Escpos, Tcp } from '@vioku/react-native-escpos';

const receipt = Escpos.receipt({ paper: 80 })
  .text('KITCHEN ORDER #42', { align: 'center', bold: true, size: [2, 2] })
  .hr('=')
  .row('Nasi Goreng x2', 'Pedas')
  .cut();

// Native one-shot: connect -> write -> close (EOF triggers immediate print)
const bytesWritten = await Tcp.send('192.168.1.101', receipt, {
  port: 9100,
  timeoutMs: 5000,
});
```

> [!NOTE]
> `Tcp.send()` does **not** close or reuse any open persistent `Tcp.connect()` session. While multi-client print servers (like PrtEasyServer) accept concurrent sockets, many hardware LAN printers only accept **one** simultaneous TCP connection — close any persistent connection to the same `host:port` first (`await Tcp.disconnect('192.168.1.101:9100')`) before calling `Tcp.send()`.

### Multi-Printer Persistent Connections (`createTcpPrinter` / `Tcp.connect`)

Unlike Bluetooth Classic/BLE (single active device), `TcpManager` supports **multiple simultaneous network printers** keyed by canonical `host:port` (lowercase hostname, bracketed IPv6):

```ts
import { Escpos, Tcp, createTcpPrinter } from '@vioku/react-native-escpos';

// Check printer availability before connecting (returns boolean; false on network IOException)
const online = await Tcp.ping('192.168.1.100', { port: 9100, timeoutMs: 2000 });

const [cashier, kitchen] = await Promise.all([
  createTcpPrinter('192.168.1.100', { port: 9100, timeoutMs: 5000 }),
  createTcpPrinter('192.168.1.101', { port: 9100, timeoutMs: 5000 }),
]);

try {
  await Promise.all([
    cashier.print(customerReceipt),
    kitchen.print(kitchenTicket),
  ]);
} finally {
  await Promise.allSettled([cashier.disconnect(), kitchen.disconnect()]);
}
```

### LAN Printer Discovery (mDNS + Multi-Port `/24` Subnet Probe)

`Tcp.startScan()` combines Android `NsdManager` mDNS discovery (`_pdl-datastream._tcp.`) with a bounded 32-thread `/24` IPv4 subnet port scanner. You can probe multiple ports at once (e.g. when a single print server exposes Cashier on `9100`, Kitchen on `9101`, and Bar on `9102`):

```ts
import { Tcp } from '@vioku/react-native-escpos';

const unsubFound = Tcp.on('deviceFound', (dev) => {
  console.log('LAN printer:', dev.name || dev.id, dev.source); // 'mdns' | 'subnet'
});
const unsubFailed = Tcp.on('scanFailed', ({ code, reason }) => {
  console.warn('LAN scan issue:', code, reason);
});
const unsubDone = Tcp.on('scanFinished', () => {
  console.log('LAN scan finished');
});

await Tcp.startScan({
  ports: [9100, 9101, 9102], // or `port: 9100` for a single port
  probeTimeoutMs: 300,
  useMdns: true,
  useSubnetScan: true,
  // subnetPrefix: '192.168.1', // optional manual override
});

// Later:
await Tcp.stopScan();
unsubFound();
unsubFailed();
unsubDone();
```

### Wi-Fi / TCP Notes & Caveats

- **Multi-printer vs `useTcpPrinter()`:** The `Tcp` namespace and `createTcpPrinter()` support multiple simultaneous printers, whereas the React hook `useTcpPrinter()` manages a single connection per hook instance. Use `Tcp` / `createTcpPrinter()` directly (or mount multiple `useTcpPrinter()` instances) for multi-printer workflows.
- **Subnet scan scope:** Auto-detected subnet probing scans IPv4 `/24` LAN networks (preferring active Wi-Fi/Ethernet via `ConnectivityManager` to avoid VPN interfaces). Direct `connect()`, `send()`, and `ping()` also accept IPv6 hosts (e.g. `Tcp.connect('::1', { port: 9100 })`, which produces the canonical connection `id` `'[::1]:9100'`).
- **Potential false positives:** Subnet probing identifies any host accepting TCP connections on the scanned port(s); non-printer services listening on port `9100` may appear in results with `source: 'subnet'`.

---

## USB Host and OTG

For wired USB thermal printers connected via a USB-C / Micro-USB OTG adapter or POS USB Hub, use the `Usb` namespace and `createUsbPrinter()`.

### Listing, Requesting Permission & Printing Over USB

```ts
import { Escpos, Usb, createUsbPrinter } from '@vioku/react-native-escpos';

async function printViaUsb(): Promise<void> {
  if (!Usb.isSupported()) {
    throw new Error('USB Host (OTG) is not supported on this device');
  }

  // Filters to USB Printer Class (0x07) & bulk-OUT printer candidates by default.
  // Pass `{ onlyPrinters: false }` to inspect all attached USB devices.
  const devices = await Usb.getDevices();
  if (devices.length === 0) {
    throw new Error('No USB printer attached');
  }

  // Automatically triggers Android's per-device USB permission dialog if needed.
  const printer = await createUsbPrinter(devices[0]!.id, {
    autoRequestPermission: true,
    timeoutMs: 5000, // per-chunk bulkTransfer timeout (increase for large raster receipts)
  });

  try {
    const receipt = Escpos.receipt({ paper: 80 })
      .text('USB OTG RECEIPT', { align: 'center', bold: true, size: [2, 2] })
      .hr('=')
      .row('Kopi Susu x2', 'Rp 36.000')
      .cut();

    await printer.print(receipt);
  } finally {
    await printer.disconnect();
  }
}
```

### Hot-Plug Events & Multi-Printer USB Hubs

`UsbManager` keys connections by Android's unique USB bus path (`device.id`, e.g. `"/dev/bus/usb/001/002"`), so multiple printers (even with identical `vendorId` / `productId`) on a USB Hub can print simultaneously:

```ts
import { Usb } from '@vioku/react-native-escpos';

const unsubAttach = Usb.on('deviceAttached', (dev) => {
  console.log('USB attached:', dev.productName || dev.id);
});
const unsubDetach = Usb.on('deviceDetached', ({ id, vendorId, productId }) => {
  console.log('USB detached:', id, vendorId, productId);
});

// Later:
unsubAttach();
unsubDetach();
```

### USB Notes & Caveats

- **Permission & `serialNumber`:** Android 10+ (API 29+) restricts reading `device.serialNumber` until USB permission is granted. `UsbDevice.serialNumber` is empty before permission and populated once granted.
- **Per-chunk `timeoutMs`:** `UsbConnectOptions.timeoutMs` (default `5_000` ms) is the `bulkTransfer` timeout per chunk (fail-fast: a timed-out chunk closes the connection). Increase `timeoutMs` (e.g. `15_000`) when printing very long raster receipts or dense images to slow printers.
- **Two-way `Usb.read(deviceId, timeoutMs)`:** Reads over the printer's bulk IN endpoint with 20 ms coalescing (max 500 ms). Returns an empty `Uint8Array` for write-only printers (no bulk IN endpoint) or when no response arrives within `timeoutMs`.

---

## Custom `PrinterTransport`

`createPrinter(transport)` is decoupled from all built-in transports. You can plug in a **custom adapter** or a **Jest mock** without changing your receipt code:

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
