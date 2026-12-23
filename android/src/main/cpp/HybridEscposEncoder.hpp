#pragma once

#include "HybridEscposEncoderSpec.hpp"

namespace margelo::nitro::vioku_reactnativeescpos {

class HybridEscposEncoder final : public HybridEscposEncoderSpec {
public:
  HybridEscposEncoder() : HybridObject(TAG) {}

  std::string getVersion() override;

  std::shared_ptr<ArrayBuffer> init() override;
  std::shared_ptr<ArrayBuffer> feedLines(double lines) override;
  std::shared_ptr<ArrayBuffer> feedDots(double dots) override;
  std::shared_ptr<ArrayBuffer> cut(double mode, double feedLines) override;
  std::shared_ptr<ArrayBuffer> drawer(double pin, double onMs, double offMs) override;
  std::shared_ptr<ArrayBuffer> beep(double count, double durationUnits) override;
  std::shared_ptr<ArrayBuffer> selfTest() override;
  std::shared_ptr<ArrayBuffer> status(double request) override;
  std::shared_ptr<ArrayBuffer> hr(double charCode, double dotsPerLine, double charsPerLine) override;

  std::shared_ptr<ArrayBuffer> text(const std::string& content, const NativeTextOptions& options) override;
  std::shared_ptr<ArrayBuffer> row(const std::string& left, const std::string& right,
                                   const NativeRowOptions& options) override;
  std::shared_ptr<ArrayBuffer> tableJson(const std::string& json) override;
  std::shared_ptr<ArrayBuffer> qr(const std::string& data, const NativeQrOptions& options) override;
  std::shared_ptr<ArrayBuffer> barcode(const std::string& data, const NativeBarcodeOptions& options) override;

  std::shared_ptr<ArrayBuffer> encodeRaster(const std::shared_ptr<ArrayBuffer>& data, double widthDots,
                                            double heightDots, double widthBytes, double align,
                                            double maxBandHeight, double cutMode, double cutFeedLines) override;

  std::shared_ptr<Promise<NativePreparedRaster>>
  prepareImageBytes(const std::shared_ptr<ArrayBuffer>& bytes, const NativeImageOptions& options) override;
  std::shared_ptr<Promise<NativePreparedRaster>>
  prepareImageBase64(const std::string& base64, const NativeImageOptions& options) override;
  std::shared_ptr<Promise<std::shared_ptr<ArrayBuffer>>>
  encodeImageBytes(const std::shared_ptr<ArrayBuffer>& bytes, const NativeImageOptions& options) override;
  std::shared_ptr<Promise<std::shared_ptr<ArrayBuffer>>>
  encodeImageBase64(const std::string& base64, const NativeImageOptions& options) override;
};

} // namespace margelo::nitro::vioku_reactnativeescpos
