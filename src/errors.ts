export type EscposErrorCode =
  | 'UNSUPPORTED_PLATFORM'
  | 'BLUETOOTH_UNSUPPORTED'
  | 'BLUETOOTH_DISABLED'
  | 'PERMISSION_DENIED'
  | 'DEVICE_NOT_FOUND'
  | 'CONNECTION_TIMEOUT'
  | 'CONNECTION_FAILED'
  | 'DISCONNECTED'
  | 'WRITE_FAILED'
  | 'INVALID_IMAGE'
  | 'UNSUPPORTED_ENCODING'
  | 'INVALID_ARGUMENT'
  | 'ENCODING_FAILED'
  | 'ASYNC_REQUIRED'
  | 'INTERNAL_ERROR';

const NATIVE_CODE_MAP: Record<number, EscposErrorCode> = {
  1: 'INVALID_ARGUMENT',
  2: 'UNSUPPORTED_ENCODING',
  3: 'INVALID_IMAGE',
  4: 'ENCODING_FAILED',
  99: 'INTERNAL_ERROR',
};

const NATIVE_ERROR_RE = /^\[ESCPOS_ERR:([A-Z0-9_]+)\]\s*(.*)$/;

const VALID_ERROR_CODES = new Set<EscposErrorCode>([
  'UNSUPPORTED_PLATFORM',
  'BLUETOOTH_UNSUPPORTED',
  'BLUETOOTH_DISABLED',
  'PERMISSION_DENIED',
  'DEVICE_NOT_FOUND',
  'CONNECTION_TIMEOUT',
  'CONNECTION_FAILED',
  'DISCONNECTED',
  'WRITE_FAILED',
  'INVALID_IMAGE',
  'UNSUPPORTED_ENCODING',
  'INVALID_ARGUMENT',
  'ENCODING_FAILED',
  'ASYNC_REQUIRED',
  'INTERNAL_ERROR',
]);

export class EscposError extends Error {
  readonly code: EscposErrorCode;
  readonly cause?: unknown;

  constructor(code: EscposErrorCode, message: string, cause?: unknown) {
    super(message);
    this.name = 'EscposError';
    this.code = code;
    this.cause = cause;
    Object.setPrototypeOf(this, new.target.prototype);
  }
}

/**
 * Converts a native C++/Rust or Kotlin error into a structured `EscposError`.
 */
export function toEscposError(
  err: unknown,
  fallbackCode: EscposErrorCode = 'INTERNAL_ERROR'
): EscposError {
  if (err instanceof EscposError) {
    return err;
  }

  const rawMessage = err instanceof Error ? err.message : String(err);
  const match = NATIVE_ERROR_RE.exec(rawMessage);
  if (match) {
    const rawCode = match[1] ?? '';
    const message = match[2] || rawMessage;
    const numeric = Number(rawCode);
    if (!Number.isNaN(numeric) && numeric in NATIVE_CODE_MAP) {
      return new EscposError(NATIVE_CODE_MAP[numeric]!, message, err);
    }
    if (VALID_ERROR_CODES.has(rawCode as EscposErrorCode)) {
      return new EscposError(rawCode as EscposErrorCode, message, err);
    }
    return new EscposError(fallbackCode, message, err);
  }

  return new EscposError(fallbackCode, rawMessage, err);
}
