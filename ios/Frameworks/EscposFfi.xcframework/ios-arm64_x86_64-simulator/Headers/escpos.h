/* Generated C ABI header for escpos-ffi (matches cbindgen.toml). */

#pragma once

#ifndef ESCPOS_FFI_H
#define ESCPOS_FFI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct EscposResult {
  uint8_t *data;
  size_t len;
  size_t cap;
  uint32_t error_code;
  char *error_message;
} EscposResult;

typedef struct EscposRasterResult {
  uint16_t width_dots;
  uint16_t height_dots;
  uint16_t width_bytes;
  EscposResult buffer;
} EscposRasterResult;

typedef struct FfiTextOptions {
  uint8_t align;
  bool bold;
  uint8_t underline;
  bool invert;
  bool rotate;
  uint8_t font;
  uint8_t size_width;
  uint8_t size_height;
  uint8_t encoding;
  int16_t code_page_number;
  uint16_t wrap_width;
  bool newline;
} FfiTextOptions;

typedef struct FfiRowOptions {
  uint16_t dots_per_line;
  uint16_t chars_per_line;
  bool bold;
  uint8_t underline;
  bool invert;
  uint8_t font;
  uint8_t encoding;
  int16_t code_page_number;
  uint8_t gap;
} FfiRowOptions;

typedef struct FfiQrOptions {
  uint8_t size;
  uint8_t level;
  uint8_t align;
  uint8_t mode;
} FfiQrOptions;

typedef struct FfiBarcodeOptions {
  uint8_t format;
  uint8_t width;
  uint8_t height;
  uint8_t hri_position;
  uint8_t hri_font;
  uint8_t align;
} FfiBarcodeOptions;

typedef struct FfiImageOptions {
  uint16_t width;
  uint16_t dots_per_line;
  uint16_t chars_per_line;
  uint8_t align;
  uint8_t dither;
  uint8_t threshold;
  uint16_t max_band_height;
  uint8_t background;
  int8_t cut_mode;
  uint8_t cut_feed_lines;
} FfiImageOptions;

const char *escpos_version(void);
void escpos_free_bytes(uint8_t *ptr, size_t len, size_t cap);
void escpos_free_error(char *msg);

EscposResult escpos_init(void);
EscposResult escpos_feed_lines(uint8_t lines);
EscposResult escpos_feed_dots(uint8_t dots);
EscposResult escpos_cut(uint8_t mode, uint8_t feed_lines);
EscposResult escpos_drawer(uint8_t pin, uint16_t on_ms, uint16_t off_ms);
EscposResult escpos_beep(uint8_t count, uint8_t duration_units);
EscposResult escpos_self_test(void);
EscposResult escpos_status(uint8_t request);
EscposResult escpos_hr(uint32_t ch, uint16_t dots_per_line, uint16_t chars_per_line);

EscposResult escpos_text(
    const uint8_t *text_ptr,
    size_t text_len,
    const FfiTextOptions *opts);

EscposResult escpos_row(
    const uint8_t *left_ptr,
    size_t left_len,
    const uint8_t *right_ptr,
    size_t right_len,
    const FfiRowOptions *opts);

EscposResult escpos_table_json(const uint8_t *json_ptr, size_t json_len);

EscposResult escpos_qr(
    const uint8_t *data_ptr,
    size_t data_len,
    const FfiQrOptions *opts);

EscposResult escpos_barcode(
    const uint8_t *data_ptr,
    size_t data_len,
    const FfiBarcodeOptions *opts);

EscposRasterResult escpos_prepare_image(
    const uint8_t *source_ptr,
    size_t source_len,
    bool is_base64,
    const FfiImageOptions *opts);

EscposResult escpos_encode_image(
    const uint8_t *source_ptr,
    size_t source_len,
    bool is_base64,
    const FfiImageOptions *opts);

EscposResult escpos_encode_raster(
    const uint8_t *data_ptr,
    size_t data_len,
    uint16_t width_dots,
    uint16_t height_dots,
    uint16_t width_bytes,
    uint8_t align,
    uint16_t max_band_height,
    int8_t cut_mode,
    uint8_t cut_feed_lines);

EscposResult tsc_encode_label_json(const uint8_t *json_ptr, size_t json_len);

#ifdef __cplusplus
}
#endif

#endif /* ESCPOS_FFI_H */
