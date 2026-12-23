# Bluetooth & Transports

[← Multilingual & Images](./multilingual-and-images.md) · [Docs Hub](./README.md) · [Next: TSC Labels →](./tsc-labels.md)

---

## Scanning & Paired Devices

```ts
import { Bluetooth } from '@vioku/react-native-escpos';

// Check & request permissions (API 24–36)
const granted = await Bluetooth.requestPermissions();
if (!granted) throw new Error('Permission denied');

// Prompt user to turn on Bluetooth if disabled
if (!(await Bluetooth.isEnabled())) {
  await Bluetooth.requestEnable();
}

// Get already-paired Bluetooth devices
const paired = await Bluetooth.getPairedDevices();

// Listen for nearby devices during discovery
const unsubFound = Bluetooth.on('deviceFound', (device) => {
  console.log('Found:', device.name, device.address);
});
const unsubDone = Bluetooth.on('discoveryFinished', () => {
  console.log('Discovery finished');
});

await Bluetooth.startDiscovery();
// Later:
await Bluetooth.stopDiscovery();
unsubFound();
unsubDone();
```

---

## Connecting & Writing Reliably

Budget thermal printers frequently drop bytes when flooded with large raster payloads or hang during `BluetoothSocket.connect()`. Built-in safeguards handle this cleanly:

```ts
import { createBluetoothPrinter, Escpos } from '@vioku/react-native-escpos';

const printer = await createBluetoothPrinter('66:22:33:44:55:66', {
  timeoutMs: 8000,   // prevents Android's 12s+ connect hang
  insecure: false,   // try secure RFCOMM first
  autoRetry: true,   // automatically fallback to insecure RFCOMM if secure fails
  write: {
    chunkSize: 512,  // chunk large payloads (e.g. images) to avoid printer buffer overflow
    delayMs: 10,     // optional inter-chunk pause in ms
  },
});

// Serialized write queue in Kotlin guarantees concurrent calls never interleave
await printer.print(Escpos.receipt().text('Order #1').cut());
await printer.disconnect();
```

---

## Connection & State Events

```ts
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

## Custom `PrinterTransport`

`createPrinter(transport)` is completely decoupled from Bluetooth. You can plug in **Wi-Fi/TCP (port 9100)**, **USB OTG**, **BLE**, or a **Jest mock** without changing a single line of your receipt code:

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
await printer.print(Escpos.receipt().text('Test').cut());
```

---

[← Multilingual & Images](./multilingual-and-images.md) · [Docs Hub](./README.md) · [Next: TSC Labels →](./tsc-labels.md)
