import { describe, expect, it } from '@jest/globals';
import { EscposError, toEscposError } from '../errors';

describe('EscposError', () => {
  it('parses structured native FFI error prefixes', () => {
    const err = toEscposError(
      new Error('[ESCPOS_ERR:3] unsupported image format')
    );
    expect(err).toBeInstanceOf(EscposError);
    expect(err.code).toBe('INVALID_IMAGE');
    expect(err.message).toBe('unsupported image format');
  });

  it('maps panic code 99 to INTERNAL_ERROR', () => {
    const err = toEscposError(
      new Error('[ESCPOS_ERR:99] internal Rust panic caught at FFI boundary')
    );
    expect(err.code).toBe('INTERNAL_ERROR');
  });

  it('parses structured Kotlin Bluetooth error codes', () => {
    const err = toEscposError(
      new Error('[ESCPOS_ERR:PERMISSION_DENIED] Missing BLUETOOTH_SCAN')
    );
    expect(err.code).toBe('PERMISSION_DENIED');
    expect(err.message).toBe('Missing BLUETOOTH_SCAN');
  });

  it('preserves existing EscposError instances', () => {
    const original = new EscposError('ASYNC_REQUIRED', 'use build()');
    expect(toEscposError(original)).toBe(original);
  });

  it('falls back cleanly for unstructured errors', () => {
    const err = toEscposError(new Error('socket closed'), 'WRITE_FAILED');
    expect(err.code).toBe('WRITE_FAILED');
    expect(err.message).toBe('socket closed');
  });
});
