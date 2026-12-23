export interface WriteOptions {
  /** Maximum bytes written per chunk to prevent thermal printer buffer overflow (default: 512). */
  chunkSize?: number;
  /** Optional delay in milliseconds between chunks (default: 0). */
  delayMs?: number;
}

/**
 * Transport-agnostic printer byte stream interface.
 *
 * Allows decoupling receipt/label encoding from Bluetooth SPP so applications
 * can easily unit-test with a mock transport or plug in TCP/USB/BLE transports.
 */
export interface PrinterTransport {
  write(data: Uint8Array, options?: WriteOptions): Promise<number>;
  disconnect(): Promise<void>;
  read?(timeoutMs?: number): Promise<Uint8Array>;
}

/**
 * Converts a `Uint8Array` view into a tightly-sized `ArrayBuffer` safe for native transfer.
 */
export function toArrayBuffer(data: Uint8Array): ArrayBuffer {
  if (
    data.byteOffset === 0 &&
    data.byteLength === data.buffer.byteLength &&
    data.buffer instanceof ArrayBuffer
  ) {
    return data.buffer;
  }
  const copy = new Uint8Array(data.byteLength);
  copy.set(data);
  return copy.buffer;
}

/**
 * Concatenates multiple `Uint8Array` chunks (ignoring falsy entries) into one buffer.
 */
export function concatBytes(
  chunks: ReadonlyArray<Uint8Array | null | undefined | false>
): Uint8Array {
  let total = 0;
  for (const chunk of chunks) {
    if (chunk) {
      total += chunk.byteLength;
    }
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    if (chunk) {
      out.set(chunk, offset);
      offset += chunk.byteLength;
    }
  }
  return out;
}
