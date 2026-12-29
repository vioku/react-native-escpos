#pragma once

#include "escpos.h"
#include <NitroModules/ArrayBuffer.hpp>
#include <cmath>
#include <cstdint>
#include <limits>
#include <memory>
#include <stdexcept>
#include <string>

namespace margelo::nitro::vioku_reactnativeescpos {

inline uint8_t checkedU8(double value, const char* name) {
  if (!std::isfinite(value) || std::trunc(value) != value || value < 0.0 || value > 255.0) {
    throw std::runtime_error(
        std::string("[ESCPOS_ERR:1] ") + name + " must be an integer in 0..=255");
  }
  return static_cast<uint8_t>(value);
}

inline int8_t checkedI8(double value, const char* name) {
  if (!std::isfinite(value) || std::trunc(value) != value || value < -128.0 || value > 127.0) {
    throw std::runtime_error(
        std::string("[ESCPOS_ERR:1] ") + name + " must be an integer in -128..=127");
  }
  return static_cast<int8_t>(value);
}

inline uint16_t checkedU16(double value, const char* name) {
  if (!std::isfinite(value) || std::trunc(value) != value || value < 0.0 || value > 65535.0) {
    throw std::runtime_error(
        std::string("[ESCPOS_ERR:1] ") + name + " must be an integer in 0..=65535");
  }
  return static_cast<uint16_t>(value);
}

inline int16_t checkedI16(double value, const char* name) {
  if (!std::isfinite(value) || std::trunc(value) != value || value < -32768.0 || value > 32767.0) {
    throw std::runtime_error(
        std::string("[ESCPOS_ERR:1] ") + name + " must be an integer in -32768..=32767");
  }
  return static_cast<int16_t>(value);
}

inline uint32_t checkedU32(double value, const char* name) {
  if (!std::isfinite(value) || std::trunc(value) != value || value < 0.0 ||
      value > static_cast<double>(std::numeric_limits<uint32_t>::max())) {
    throw std::runtime_error(
        std::string("[ESCPOS_ERR:1] ") + name + " must be a valid u32 integer");
  }
  return static_cast<uint32_t>(value);
}

/**
 * Unwraps an `EscposResult` into a zero-copy owning Nitro `ArrayBuffer`.
 * Throws `std::runtime_error` with a `[ESCPOS_ERR:<code>]` prefix on failure.
 */
inline std::shared_ptr<ArrayBuffer> unwrapEscposResult(EscposResult result) {
  if (result.error_code != 0) {
    std::string message =
        result.error_message != nullptr ? std::string(result.error_message) : "unknown native error";
    if (result.error_message != nullptr) {
      escpos_free_error(result.error_message);
    }
    if (result.data != nullptr) {
      escpos_free_bytes(result.data, result.len, result.cap);
    }
    throw std::runtime_error("[ESCPOS_ERR:" + std::to_string(result.error_code) + "] " + message);
  }

  if (result.data == nullptr || result.len == 0) {
    if (result.data != nullptr) {
      escpos_free_bytes(result.data, result.len, result.cap);
    }
    return ArrayBuffer::allocate(0);
  }

  uint8_t* ptr = result.data;
  size_t len = result.len;
  size_t cap = result.cap;
  return ArrayBuffer::wrap(ptr, len, [ptr, len, cap]() { escpos_free_bytes(ptr, len, cap); });
}

} // namespace margelo::nitro::vioku_reactnativeescpos
