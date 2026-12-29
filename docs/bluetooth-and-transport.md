# Bluetooth & Transports

[← Multilingual & Images](./multilingual-and-images.md) · [Docs Hub](./README.md) · [Next: TSC Labels →](./tsc-labels.md)

---

## Bluetooth Classic (SPP) — Scanning & Paired Devices (Android Only)

> [!NOTE]
> **Android Only:** Classic Bluetooth (SPP / RFCOMM) is supported on **Android only** because Apple restricts non-MFi SPP on iOS. Always guard `Bluetooth` calls with `Platform.OS === 'android'`, or use [BLE (GATT)](#bluetooth-low-energy-ble) / [Wi-Fi and LAN (TCP/IP)](#wi-fi-and-lan-tcpip) for cross-platform Android & iOS printing.

```ts
import { Platform } from 'react-native';
import { Bluetooth } from '@vioku/react-native-escpos';

async function scanForPrinters(): Promise<() => Promise<void>> {
  if (Platform.OS !== 'android') {
    return async () => {};
  }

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

## SPP Printer Lifecycle: Connect, Print & Disconnect (Android Only)

Budget thermal printers frequently drop bytes when flooded with large raster payloads or hang during `BluetoothSocket.connect()`. Built-in safeguards handle timeouts, RFCOMM fallback, and serialized chunked writes.

Always disconnect inside `finally` (or manage a long-lived connection via [`usePrinter()`](./react-hooks.md)) to avoid leaking an open SPP socket:

```ts
import { Platform } from 'react-native';
import {
  Escpos,
  EscposError,
  createBluetoothPrinter,
} from '@vioku/react-native-escpos';

async function printOrder(macAddress: string): Promise<void> {
  if (Platform.OS !== 'android') {
    throw new EscposError(
      'UNSUPPORTED_PLATFORM',
      'Bluetooth Classic (SPP) is Android-only; use createBlePrinter() or Tcp.send() on iOS'
    );
  }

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

### Checking Active Connection & Unpairing (Android Only)

```ts
import { Platform } from 'react-native';
import { Bluetooth } from '@vioku/react-native-escpos';

async function manageSppBonding(macAddress: string): Promise<void> {
  if (Platform.OS !== 'android') {
    return;
  }

  // Check the currently connected SPP device (or null if disconnected)
  const active = await Bluetooth.getConnectedDevice();
  console.log('Active SPP device:', active);

  // Remove Android bonding for a paired device MAC address
  await Bluetooth.unpair(macAddress);
}
```

---

## SPP Connection & State Events (Android Only)

Every `Bluetooth.on(...)` call returns an unsubscribe function. Always call the returned function when unmounting or cleaning up:

```ts
import { Platform } from 'react-native';
import { Bluetooth } from '@vioku/react-native-escpos';

function subscribeSppEvents(): () => void {
  if (Platform.OS !== 'android') {
    return () => {};
  }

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

  // Return cleanup callback to remove all listeners
  return () => {
    unsubConnected();
    unsubDisconnected();
    unsubFailed();
    unsubState();
  };
}
```

---

## Two-Way Printer Status (`DLE EOT`) (Android SPP)

For printers that support real-time status queries over SPP (use `Ble.write()` / `Ble.read()` or `Tcp.write()` / `Tcp.read()` on iOS):

```ts
import { Platform } from 'react-native';
import { Bluetooth, Escpos } from '@vioku/react-native-escpos';

async function checkPaperRollStatus(): Promise<boolean | null> {
  if (Platform.OS !== 'android') {
    return null;
  }

  await Bluetooth.write(Escpos.status('paperRoll'));
  const response = await Bluetooth.read(1000); // timeoutMs
  if (response.length > 0) {
    const statusByte = response[0]!;
    return (statusByte & 0x60) === 0x60; // true = paper out
  }
  return null;
}
```

---

## Bluetooth Low Energy (BLE)

For dual-mode or BLE-only thermal printers on **both Android and iOS**, use the `Ble` namespace and `createBlePrinter()`.
- **Android:** Shares the API 24–36 runtime permission flow (`neverForLocation` on Android 12+).
- **iOS:** Backed by Apple's `CoreBluetooth` (`CBCentralManager` initialized lazily so startup never triggers a surprise permission prompt). Declare `NSBluetoothAlwaysUsageDescription` in `Info.plist`.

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
    const enabled = await Ble.requestEnable(); // Opens dialog on Android; returns current state on iOS
    if (!enabled) {
      throw new Error('Bluetooth is disabled');
    }
  }

  let printerAddress = '';
  const unsubFound = Ble.on('deviceFound', (device) => {
    // Android: MAC address ("AA:BB:CC:DD:EE:FF")
    // iOS: CoreBluetooth peripheral UUID ("550E8400-E29B-41D4-A716-446655440000")
    console.log('BLE found:', device.name, device.address, `${device.rssi} dBm`);
    if (!printerAddress && device.name) {
      printerAddress = device.address;
    }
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

  const printer = await createBlePrinter(printerAddress, {
    timeoutMs: 10_000,
    mtu: 512, // Android negotiates ATT MTU; iOS reads maximumWriteValueLength automatically (capped by mtu - 3 if lower)
    autoRetry: true, // retries once on transient Android GATT 133 or transient iOS CoreBluetooth connect errors
    // Optional overrides when a printer exposes multiple writable characteristics:
    // serviceUuid: '18F0', // accepts 16-bit, 32-bit, or 128-bit UUIDs
    // writeCharacteristicUuid: '2AF1',
    // notifyCharacteristicUuid: '2AF0',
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

### BLE vs Bluetooth Classic Differences & iOS Notes

- **Cross-platform `Ble` vs Android-only `Bluetooth` (SPP):** `Ble` works natively on both **Android** and **iOS** (`CoreBluetooth`), including `Ble.on('bluetoothStateChanged', ...)` and `useBleState()`. Classic `Bluetooth` (SPP) is Android-only due to Apple's MFi restriction.
- **Device `address` format (Android MAC vs iOS UUID):** Android exposes Bluetooth MAC addresses (`"AA:BB:CC:DD:EE:FF"`), whereas Apple hides MAC addresses for privacy and exposes a per-app RFC-4122 peripheral UUID (`"550E8400-E29B-41D4-A716-446655440000"`). Persist `device.address` as an opaque string — on iOS, `Ble.connect(savedUuid)` first checks the active scan cache and then falls back to `CBCentralManager.retrievePeripherals(withIdentifiers:)`. Note that `retrievePeripherals` only resolves peripherals previously known to CoreBluetooth on that device; if it returns empty (e.g. a printer never connected before or after a Bluetooth cache reset), `connect()` throws `DEVICE_NOT_FOUND` and you should run `Ble.startScan()` first.
- **Background BLE printing on iOS:** If your app must finish a print job or maintain a BLE connection while backgrounded, declare `UIBackgroundModes` with `bluetooth-central` in `Info.plist`. Without it, iOS suspends the app shortly after moving to the background and active BLE writes will stall or disconnect.
- **3-tier GATT discovery (any printer UUID works):**
  1. Explicit `serviceUuid` / `writeCharacteristicUuid` / `notifyCharacteristicUuid` overrides if provided (16-bit, 32-bit, or 128-bit UUIDs).
  2. Priority well-known thermal printer profiles (`18F0`/`2AF1`, `FFF0`/`FFF2`, `49535343-...` ISSC, `E7810A71-...` Star/Epson, `AE30`/`AE01`, `FFE0`/`FFE1` HM-10, `6E400001`/`6E400002` Nordic UART).
  3. **Universal fallback** across all non-system GATT services (skipping `1800`/`1801`/`180A`/`180F`) so printers with custom/proprietary vendor UUIDs work automatically.
- **Backpressure & pacing:** On iOS, `.writeWithoutResponse` strictly respects `CBPeripheral.canSendWriteWithoutResponse` and suspends until `peripheralIsReady(toSendWriteWithoutResponse:)` with a 5 s fail-fast stall watchdog. Always pass a small `delayMs` (e.g. `5–10` ms) for budget thermal printers with small RAM buffers.
- **Two-way `Ble.read(timeoutMs)` semantics:**
  - Requires the printer to expose a `NOTIFY` or `INDICATE` characteristic (enabled automatically during `connect()` — awaited on Android and best-effort up to 2 s on iOS before returning so connect never hangs on quirky printers).
  - Returns an empty `Uint8Array` (`length === 0`) when no notification arrives within `timeoutMs`.
  - Coalesces multi-notification responses arriving within 20 ms of each packet (up to 500 ms total, bounded at 64 KB).

---

## Wi-Fi and LAN (TCP/IP)

For Ethernet or Wi-Fi thermal printers (raw TCP port `9100` / HP JetDirect / AppSocket) and print servers (such as PrtEasyServer or Windows raw spoolers) on **both Android and iOS**, use the `Tcp` namespace and `createTcpPrinter()`.
- **Android:** No runtime permissions required (`INTERNET` and `ACCESS_NETWORK_STATE` are merged automatically).
- **iOS:** Backed by Apple's `Network.framework` + `dnssd`. Declare `NSLocalNetworkUsageDescription` and `NSBonjourServices` (`["_pdl-datastream._tcp"]`) in `Info.plist`. If the user denies Local Network access, `Tcp.connect()`, `Tcp.ping()`, `Tcp.send()`, and `useTcpScan()` report `EscposError('PERMISSION_DENIED')`.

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

`Tcp.startScan()` combines mDNS / Bonjour discovery (`_pdl-datastream._tcp.` via Android `NsdManager` / iOS `NWBrowser` + `dnssd` without opening port 9100 during discovery) with a bounded 32-slot `/24` IPv4 subnet port scanner. You can probe multiple ports at once (e.g. when a single print server exposes Cashier on `9100`, Kitchen on `9101`, and Bar on `9102`):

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
- **Subnet scan scope:** Auto-detected subnet probing scans IPv4 `/24` LAN networks (preferring active Wi-Fi/Ethernet via Android `ConnectivityManager` / iOS `getifaddrs()` `en0`/`en*` while skipping VPN `utun*`, cellular, and link-local interfaces). Direct `connect()`, `send()`, and `ping()` also accept IPv6 hosts (e.g. `Tcp.connect('::1', { port: 9100 })`, which produces the canonical connection `id` `'[::1]:9100'`).
- **Potential false positives:** Subnet probing identifies any host accepting TCP connections on the scanned port(s); non-printer services listening on port `9100` may appear in results with `source: 'subnet'`.

---

## USB Host and OTG (Android Only)

> [!NOTE]
> **Android Only:** Raw USB Host bulk transfers are supported on **Android only** (iOS does not expose raw USB Host APIs to standard apps). Always guard `Usb` calls with `Platform.OS === 'android'`.

For wired USB thermal printers connected to an Android device via a USB-C / Micro-USB OTG adapter or POS USB Hub, use the `Usb` namespace and `createUsbPrinter()`.

### Listing, Requesting Permission & Printing Over USB

```ts
import { Platform } from 'react-native';
import { Escpos, Usb, createUsbPrinter } from '@vioku/react-native-escpos';

async function printViaUsb(): Promise<void> {
  if (Platform.OS !== 'android' || !Usb.isSupported()) {
    throw new Error('USB Host (OTG) is only supported on Android devices');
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
import { Platform } from 'react-native';
import { Usb } from '@vioku/react-native-escpos';

function subscribeUsbHotPlug(): () => void {
  if (Platform.OS !== 'android') {
    return () => {};
  }

  const unsubAttach = Usb.on('deviceAttached', (dev) => {
    console.log('USB attached:', dev.productName || dev.id);
  });
  const unsubDetach = Usb.on('deviceDetached', ({ id, vendorId, productId }) => {
    console.log('USB detached:', id, vendorId, productId);
  });

  return () => {
    unsubAttach();
    unsubDetach();
  };
}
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
