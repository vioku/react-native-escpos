import { EscposError } from '../errors';
import type { ResolvedPaper } from './types';

/**
 * Validates that `value` is a finite integer within `[min, max]`.
 * Throws `EscposError('INVALID_ARGUMENT')` on fractions, `NaN`, `±Infinity`, or out-of-range numbers.
 */
export function assertIntInRange(
  value: number,
  min: number,
  max: number,
  name: string
): number {
  if (
    typeof value !== 'number' ||
    !Number.isInteger(value) ||
    value < min ||
    value > max
  ) {
    throw new EscposError(
      'INVALID_ARGUMENT',
      `${name} must be an integer in ${min}..=${max} (got ${String(value)})`
    );
  }
  return value;
}

/**
 * Validates that `value` is a finite number within `[min, max]`.
 * Throws `EscposError('INVALID_ARGUMENT')` on `NaN`, `±Infinity`, or out-of-range numbers.
 */
export function assertFiniteInRange(
  value: number,
  min: number,
  max: number,
  name: string
): number {
  if (
    typeof value !== 'number' ||
    !Number.isFinite(value) ||
    value < min ||
    value > max
  ) {
    throw new EscposError(
      'INVALID_ARGUMENT',
      `${name} must be a finite number in ${min}..=${max} (got ${String(value)})`
    );
  }
  return value;
}

/**
 * Validates resolved paper dimensions before crossing the native FFI boundary.
 */
export function validatePaper(paper: ResolvedPaper): ResolvedPaper {
  assertIntInRange(paper.dotsPerLine, 1, 65535, 'paper.dotsPerLine');
  assertIntInRange(paper.charsPerLine, 1, 65535, 'paper.charsPerLine');
  return paper;
}
