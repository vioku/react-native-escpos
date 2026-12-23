#include "HybridEscposEncoder.hpp"
#include "EscposFfiHelper.hpp"

#include <cstdint>
#include <stdexcept>
#include <vector>

namespace margelo::nitro::vioku_reactnativeescpos {

namespace {

FfiImageOptions toFfiImageOptions(const NativeImageOptions& opts) {
  return FfiImageOptions{
      .width = checkedU16(opts.width, "width"),
      .dots_per_line = checkedU16(opts.dotsPerLine, "dotsPerLine"),
      .chars_per_line = checkedU16(opts.charsPerLine, "charsPerLine"),
      .align = checkedU8(opts.align, "align"),
      .dither = checkedU8(opts.dither, "dither"),
      .threshold = checkedU8(opts.threshold, "threshold"),
      .max_band_height = checkedU16(opts.maxBandHeight, "maxBandHeight"),
      .background = checkedU8(opts.background, "background"),
      .cut_mode = checkedI8(opts.cutMode, "cutMode"),
      .cut_feed_lines = checkedU8(opts.cutFeedLines, "cutFeedLines"),
  };
}

NativePreparedRaster unwrapRasterResult(EscposRasterResult result) {
  auto buffer = unwrapEscposResult(result.buffer);
  return NativePreparedRaster(
      static_cast<double>(result.width_dots),
      static_cast<double>(result.height_dots),
      static_cast<double>(result.width_bytes),
      std::move(buffer));
}

} // namespace

std::string HybridEscposEncoder::getVersion() {
  const char* ver = escpos_version();
  return ver != nullptr ? std::string(ver) : std::string();
}

std::shared_ptr<ArrayBuffer> HybridEscposEncoder::init() {
  return unwrapEscposResult(escpos_init());
}

std::shared_ptr<ArrayBuffer> HybridEscposEncoder::feedLines(double lines) {
  return unwrapEscposResult(escpos_feed_lines(checkedU8(lines, "lines")));
}

std::shared_ptr<ArrayBuffer> HybridEscposEncoder::feedDots(double dots) {
  return unwrapEscposResult(escpos_feed_dots(checkedU8(dots, "dots")));
}

std::shared_ptr<ArrayBuffer> HybridEscposEncoder::cut(double mode, double feedLines) {
  return unwrapEscposResult(
      escpos_cut(checkedU8(mode, "mode"), checkedU8(feedLines, "feedLines")));
}

std::shared_ptr<ArrayBuffer> HybridEscposEncoder::drawer(double pin, double onMs, double offMs) {
  return unwrapEscposResult(escpos_drawer(
      checkedU8(pin, "pin"), checkedU16(onMs, "onMs"), checkedU16(offMs, "offMs")));
}

std::shared_ptr<ArrayBuffer> HybridEscposEncoder::beep(double count, double durationUnits) {
  return unwrapEscposResult(escpos_beep(
      checkedU8(count, "count"), checkedU8(durationUnits, "durationUnits")));
}

std::shared_ptr<ArrayBuffer> HybridEscposEncoder::selfTest() {
  return unwrapEscposResult(escpos_self_test());
}

std::shared_ptr<ArrayBuffer> HybridEscposEncoder::status(double request) {
  return unwrapEscposResult(escpos_status(checkedU8(request, "request")));
}

std::shared_ptr<ArrayBuffer> HybridEscposEncoder::hr(double charCode, double dotsPerLine,
                                                     double charsPerLine) {
  return unwrapEscposResult(escpos_hr(
      checkedU32(charCode, "charCode"),
      checkedU16(dotsPerLine, "dotsPerLine"),
      checkedU16(charsPerLine, "charsPerLine")));
}

std::shared_ptr<ArrayBuffer> HybridEscposEncoder::text(const std::string& content,
                                                       const NativeTextOptions& options) {
  FfiTextOptions opts{
      .align = checkedU8(options.align, "align"),
      .bold = options.bold,
      .underline = checkedU8(options.underline, "underline"),
      .invert = options.invert,
      .rotate = options.rotate,
      .font = checkedU8(options.font, "font"),
      .size_width = checkedU8(options.sizeWidth, "sizeWidth"),
      .size_height = checkedU8(options.sizeHeight, "sizeHeight"),
      .encoding = checkedU8(options.encoding, "encoding"),
      .code_page_number = checkedI16(options.codePageNumber, "codePageNumber"),
      .wrap_width = checkedU16(options.wrapWidth, "wrapWidth"),
      .newline = options.newline,
  };
  return unwrapEscposResult(escpos_text(
      reinterpret_cast<const uint8_t*>(content.data()), content.size(), &opts));
}

std::shared_ptr<ArrayBuffer> HybridEscposEncoder::row(const std::string& left,
                                                      const std::string& right,
                                                      const NativeRowOptions& options) {
  FfiRowOptions opts{
      .dots_per_line = checkedU16(options.dotsPerLine, "dotsPerLine"),
      .chars_per_line = checkedU16(options.charsPerLine, "charsPerLine"),
      .bold = options.bold,
      .underline = checkedU8(options.underline, "underline"),
      .invert = options.invert,
      .font = checkedU8(options.font, "font"),
      .encoding = checkedU8(options.encoding, "encoding"),
      .code_page_number = checkedI16(options.codePageNumber, "codePageNumber"),
      .gap = checkedU8(options.gap, "gap"),
  };
  return unwrapEscposResult(escpos_row(
      reinterpret_cast<const uint8_t*>(left.data()),
      left.size(),
      reinterpret_cast<const uint8_t*>(right.data()),
      right.size(),
      &opts));
}

std::shared_ptr<ArrayBuffer> HybridEscposEncoder::tableJson(const std::string& json) {
  return unwrapEscposResult(
      escpos_table_json(reinterpret_cast<const uint8_t*>(json.data()), json.size()));
}

std::shared_ptr<ArrayBuffer> HybridEscposEncoder::qr(const std::string& data,
                                                     const NativeQrOptions& options) {
  FfiQrOptions opts{
      .size = checkedU8(options.size, "size"),
      .level = checkedU8(options.level, "level"),
      .align = checkedU8(options.align, "align"),
      .mode = checkedU8(options.mode, "mode"),
  };
  return unwrapEscposResult(
      escpos_qr(reinterpret_cast<const uint8_t*>(data.data()), data.size(), &opts));
}

std::shared_ptr<ArrayBuffer> HybridEscposEncoder::barcode(const std::string& data,
                                                          const NativeBarcodeOptions& options) {
  FfiBarcodeOptions opts{
      .format = checkedU8(options.format, "format"),
      .width = checkedU8(options.width, "width"),
      .height = checkedU8(options.height, "height"),
      .hri_position = checkedU8(options.hriPosition, "hriPosition"),
      .hri_font = checkedU8(options.hriFont, "hriFont"),
      .align = checkedU8(options.align, "align"),
  };
  return unwrapEscposResult(
      escpos_barcode(reinterpret_cast<const uint8_t*>(data.data()), data.size(), &opts));
}

std::shared_ptr<ArrayBuffer>
HybridEscposEncoder::encodeRaster(const std::shared_ptr<ArrayBuffer>& data, double widthDots,
                                  double heightDots, double widthBytes, double align,
                                  double maxBandHeight, double cutMode, double cutFeedLines) {
  if (data == nullptr) {
    throw std::runtime_error("[ESCPOS_ERR:3] raster data buffer is null");
  }
  return unwrapEscposResult(escpos_encode_raster(
      data->data(),
      data->size(),
      checkedU16(widthDots, "widthDots"),
      checkedU16(heightDots, "heightDots"),
      checkedU16(widthBytes, "widthBytes"),
      checkedU8(align, "align"),
      checkedU16(maxBandHeight, "maxBandHeight"),
      checkedI8(cutMode, "cutMode"),
      checkedU8(cutFeedLines, "cutFeedLines")));
}

std::shared_ptr<Promise<NativePreparedRaster>>
HybridEscposEncoder::prepareImageBytes(const std::shared_ptr<ArrayBuffer>& bytes,
                                       const NativeImageOptions& options) {
  if (bytes == nullptr) {
    throw std::runtime_error("[ESCPOS_ERR:3] image bytes buffer is null");
  }
  // Copy JS-backed ArrayBuffer synchronously on JS thread before dispatching to ThreadPool.
  std::vector<uint8_t> input(bytes->data(), bytes->data() + bytes->size());
  FfiImageOptions ffiOpts = toFfiImageOptions(options);
  return Promise<NativePreparedRaster>::async([input = std::move(input), ffiOpts]() {
    return unwrapRasterResult(escpos_prepare_image(input.data(), input.size(), false, &ffiOpts));
  });
}

std::shared_ptr<Promise<NativePreparedRaster>>
HybridEscposEncoder::prepareImageBase64(const std::string& base64,
                                        const NativeImageOptions& options) {
  FfiImageOptions ffiOpts = toFfiImageOptions(options);
  return Promise<NativePreparedRaster>::async([base64, ffiOpts]() {
    return unwrapRasterResult(escpos_prepare_image(
        reinterpret_cast<const uint8_t*>(base64.data()), base64.size(), true, &ffiOpts));
  });
}

std::shared_ptr<Promise<std::shared_ptr<ArrayBuffer>>>
HybridEscposEncoder::encodeImageBytes(const std::shared_ptr<ArrayBuffer>& bytes,
                                      const NativeImageOptions& options) {
  if (bytes == nullptr) {
    throw std::runtime_error("[ESCPOS_ERR:3] image bytes buffer is null");
  }
  std::vector<uint8_t> input(bytes->data(), bytes->data() + bytes->size());
  FfiImageOptions ffiOpts = toFfiImageOptions(options);
  return Promise<std::shared_ptr<ArrayBuffer>>::async([input = std::move(input), ffiOpts]() {
    return unwrapEscposResult(escpos_encode_image(input.data(), input.size(), false, &ffiOpts));
  });
}

std::shared_ptr<Promise<std::shared_ptr<ArrayBuffer>>>
HybridEscposEncoder::encodeImageBase64(const std::string& base64,
                                       const NativeImageOptions& options) {
  FfiImageOptions ffiOpts = toFfiImageOptions(options);
  return Promise<std::shared_ptr<ArrayBuffer>>::async([base64, ffiOpts]() {
    return unwrapEscposResult(escpos_encode_image(
        reinterpret_cast<const uint8_t*>(base64.data()), base64.size(), true, &ffiOpts));
  });
}

} // namespace margelo::nitro::vioku_reactnativeescpos
