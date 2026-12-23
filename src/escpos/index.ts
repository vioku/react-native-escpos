import { EscposCore, __setEscposNativeForTests } from './encoder';
import {
  ReceiptBuilder,
  type ReceiptOptions,
  type ReceiptStyleDefaults,
} from './receipt';

export const Escpos = {
  ...EscposCore,

  /**
   * Creates a fluent `ReceiptBuilder` supporting `.group()`, `.each()`, `.if()`, and lazy `.image()`.
   */
  receipt(options?: ReceiptOptions): ReceiptBuilder {
    return new ReceiptBuilder(options);
  },
};

export { __setEscposNativeForTests };
export * from './types';
export { ReceiptBuilder, type ReceiptOptions, type ReceiptStyleDefaults };
