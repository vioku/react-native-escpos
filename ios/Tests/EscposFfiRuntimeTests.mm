#import <XCTest/XCTest.h>

#include "HybridEscposEncoder.hpp"
#include "HybridTscEncoder.hpp"
#include "escpos.h"

#include <cstring>
#include <future>
#include <stdexcept>
#include <string>
#include <vector>

using namespace margelo::nitro;
using namespace margelo::nitro::vioku_reactnativeescpos;

namespace {

// Valid 32x32 RGBA PNG (same embedded sample as example/src/enginePreview.ts)
const char* kSamplePngBase64 =
    "iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAYAAABzenr0AAABO0lEQVR4nN2Xra6EMBCFeQQkEotEIrFIJBKJRSKRWCQSicQikUgsEskrnM2ITW64h+U37WbFKDqnX1rOzNQwDAOa4wsBHMeB67rwPA++7yMIAoRhiCiKEMcxkiRBmqbIsgx5nqMoCpRliaqqUNc1mqZB27boug5932MYBozjeO4Enga4dAVPARy6AtM06YK7AExzWRYOYFkWTbgKwLTmef4MYNs2TTwLwDSmaToGIC5gAkcBWK644BSAuIAJ7QGwnLcNTwOIC5jgFgBb+7cOXAIQFzDhNQBbsy5ElwHEBWyDNwD7xirhLQBxwUYh+Rdbpfg2gLhgb/NPveARAHHB1uZ7zeg3ALRegdafUKsNtRYiJqysFDNBZc2ICSlrx0xA2UDCEpWNZCxB2VDKQulYvg6tD5OveJopDL0AL5znDjpcqDEGAAAAAElFTkSuQmCC";

} // namespace

@interface EscposFfiRuntimeTests : XCTestCase
@end

@implementation EscposFfiRuntimeTests

- (void)testDirectRustFfiVersionAndInit {
  const char* version = escpos_version();
  XCTAssertTrue(version != nullptr && std::strlen(version) > 0);

  EscposResult res = escpos_init();
  XCTAssertEqual(res.error_code, 0u);
  XCTAssertEqual(res.len, 2u);
  XCTAssertTrue(res.data != nullptr);
  XCTAssertEqual(res.data[0], 0x1B);
  XCTAssertEqual(res.data[1], 0x40);
  escpos_free_bytes(res.data, res.len, res.cap);
}

- (void)testHybridEscposEncoderSyncCommandsAndValidation {
  auto encoder = std::make_shared<HybridEscposEncoder>();

  std::string ver = encoder->getVersion();
  XCTAssertFalse(ver.empty());

  auto initBuf = encoder->init();
  XCTAssertEqual(initBuf->size(), 2u);
  XCTAssertEqual(initBuf->data()[0], 0x1B);
  XCTAssertEqual(initBuf->data()[1], 0x40);

  auto feedBuf = encoder->feedLines(3);
  XCTAssertEqual(feedBuf->size(), 3u);
  XCTAssertEqual(feedBuf->data()[2], 0x03);

  // Fractional integer argument must be rejected with [ESCPOS_ERR:1]
  BOOL threwFraction = NO;
  try {
    (void)encoder->feedLines(2.7);
  } catch (const std::runtime_error& e) {
    threwFraction = std::string(e.what()).find("[ESCPOS_ERR:1]") != std::string::npos;
  }
  XCTAssertTrue(threwFraction, @"Expected checkedU8 to reject fractional value 2.7");

  // Text, tableJson, QR raster, barcode
  NativeTextOptions textOpts(0, true, 0, false, false, 0, 1, 1, 0, -1, 0, true);
  auto textBuf = encoder->text("TOKO MAJU", textOpts);
  XCTAssertGreaterThan(textBuf->size(), 9u);

  auto tableBuf = encoder->tableJson(
      R"({"columns":[{"header":"Item","width":16},{"header":"Price","width":12,"align":"right"}],"rows":[["Kopi","18.000"]],"dotsPerLine":384,"charsPerLine":32,"separator":"-","columnGap":1,"headerBold":true,"encoding":"cp437","codePageNumber":null})");
  XCTAssertGreaterThan(tableBuf->size(), 20u);

  NativeQrOptions qrRasterOpts(4, 1, 1, 1);
  auto qrBuf = encoder->qr("https://github.com/vioku/react-native-escpos", qrRasterOpts);
  XCTAssertGreaterThan(qrBuf->size(), 50u);

  NativeBarcodeOptions bcOpts(73, 2, 64, 2, 0, 1);
  auto bcBuf = encoder->barcode("123456789012", bcOpts);
  XCTAssertGreaterThan(bcBuf->size(), 15u);
}

- (void)testHybridEscposEncoderAsyncImagePipeline {
  auto encoder = std::make_shared<HybridEscposEncoder>();
  NativeImageOptions imgOpts(128, 384, 32, 1, 2, 128, 256, 0, -1, 0);

  auto promise = encoder->prepareImageBase64(kSamplePngBase64, imgOpts);
  std::promise<NativePreparedRaster> done;
  auto future = done.get_future();

  promise->addOnResolvedListener([&done](const NativePreparedRaster& raster) {
    done.set_value(raster);
  });
  promise->addOnRejectedListener([&done](const std::exception_ptr& err) {
    done.set_exception(err);
  });

  XCTAssertEqual(future.wait_for(std::chrono::seconds(5)), std::future_status::ready);
  NativePreparedRaster raster = future.get();
  XCTAssertEqual(raster.widthDots, 128.0);
  XCTAssertEqual(raster.widthBytes, 16.0);
  XCTAssertGreaterThan(raster.heightDots, 10.0);
  XCTAssertEqual(raster.data->size(), static_cast<size_t>(raster.widthBytes * raster.heightDots));

  auto encoded = encoder->encodeRaster(
      raster.data, raster.widthDots, raster.heightDots, raster.widthBytes, 1, 256, 1, 3);
  XCTAssertGreaterThan(encoded->size(), raster.data->size());
}

- (void)testHybridTscEncoderAsyncLabel {
  auto tsc = std::make_shared<HybridTscEncoder>();
  const std::string json =
      R"({"paper":{"widthMm":60,"heightMm":40,"gapMm":2},"density":8,"speed":4,"copies":1,"elements":[{"type":"text","text":"IOS-XCTEST","x":20,"y":20}]})";

  auto promise = tsc->encodeLabelJson(json);
  std::promise<std::shared_ptr<ArrayBuffer>> done;
  auto future = done.get_future();

  promise->addOnResolvedListener([&done](const std::shared_ptr<ArrayBuffer>& buf) {
    done.set_value(buf);
  });
  promise->addOnRejectedListener([&done](const std::exception_ptr& err) {
    done.set_exception(err);
  });

  XCTAssertEqual(future.wait_for(std::chrono::seconds(5)), std::future_status::ready);
  auto buf = future.get();
  std::string tspl(reinterpret_cast<const char*>(buf->data()), buf->size());
  XCTAssertTrue(tspl.find("SIZE 60 mm,40 mm") != std::string::npos);
  XCTAssertTrue(tspl.find("IOS-XCTEST") != std::string::npos);
  XCTAssertTrue(tspl.find("PRINT 1,1") != std::string::npos);
}

@end
