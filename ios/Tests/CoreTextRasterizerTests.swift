import XCTest
import NitroModules
@testable import ViokuReactNativeEscpos

final class CoreTextRasterizerTests: XCTestCase {

  // MARK: - Pixel Inspection Helpers

  private func pixelIsBlack(_ raster: CoreTextRasterizer.RenderedRaster, x: Int, y: Int) -> Bool {
    let byte = raster.data[y * raster.widthBytes + (x >> 3)]
    let mask = UInt8(0x80 >> (x & 7))
    return (byte & mask) != 0
  }

  private func blackPixelCount(_ raster: CoreTextRasterizer.RenderedRaster) -> Int {
    var total = 0
    for y in 0..<raster.heightDots {
      for x in 0..<raster.widthDots where pixelIsBlack(raster, x: x, y: y) {
        total += 1
      }
    }
    return total
  }

  private func inkBounds(_ raster: CoreTextRasterizer.RenderedRaster) -> (minX: Int, maxX: Int, minY: Int, maxY: Int) {
    var minX = Int.max
    var maxX = -1
    var minY = Int.max
    var maxY = -1
    for y in 0..<raster.heightDots {
      for x in 0..<raster.widthDots where pixelIsBlack(raster, x: x, y: y) {
        minX = min(minX, x)
        maxX = max(maxX, x)
        minY = min(minY, y)
        maxY = max(maxY, y)
      }
    }
    return (minX, maxX, minY, maxY)
  }

  private func centroidX(_ raster: CoreTextRasterizer.RenderedRaster) -> Double {
    var sumX = 0.0
    var count = 0.0
    for y in 0..<raster.heightDots {
      for x in 0..<raster.widthDots where pixelIsBlack(raster, x: x, y: y) {
        sumX += Double(x)
        count += 1.0
      }
    }
    return count > 0 ? sumX / count : -1.0
  }

  // MARK: - Golden & Behavior Tests

  func testOrientationRightSideUp() throws {
    let config = try RasterTextConfig(
      widthDots: 200, fontSize: 64, bold: true, underline: false, invert: false, align: 1, lineSpacing: 1.15
    )
    let raster = try CoreTextRasterizer.renderToBytes(text: "T", config: config)
    XCTAssertEqual(raster.data.count, raster.widthBytes * raster.heightDots)

    let bounds = inkBounds(raster)
    XCTAssertGreaterThan(bounds.maxY, bounds.minY + 10)
    let inkH = bounds.maxY - bounds.minY + 1

    var topInk = 0
    var bottomInk = 0
    for y in bounds.minY..<(bounds.minY + inkH / 3) {
      for x in 0..<raster.widthDots where pixelIsBlack(raster, x: x, y: y) { topInk += 1 }
    }
    for y in (bounds.maxY - inkH / 3)...bounds.maxY {
      for x in 0..<raster.widthDots where pixelIsBlack(raster, x: x, y: y) { bottomInk += 1 }
    }
    XCTAssertGreaterThan(topInk, bottomInk * 2, "T glyph must be wider at the top than the bottom (not upside-down)")
  }

  func testUnderlineInLowerHalf() throws {
    let plain = try CoreTextRasterizer.renderToBytes(
      text: "HELLO",
      config: try RasterTextConfig(widthDots: 384, fontSize: 32, bold: false, underline: false, invert: false, align: 0, lineSpacing: 1.15)
    )
    let underlined = try CoreTextRasterizer.renderToBytes(
      text: "HELLO",
      config: try RasterTextConfig(widthDots: 384, fontSize: 32, bold: false, underline: true, invert: false, align: 0, lineSpacing: 1.15)
    )
    XCTAssertGreaterThan(blackPixelCount(underlined), blackPixelCount(plain))

    var addedYMin = Int.max
    for y in 0..<min(plain.heightDots, underlined.heightDots) {
      for x in 0..<plain.widthDots {
        if pixelIsBlack(underlined, x: x, y: y) && !pixelIsBlack(plain, x: x, y: y) {
          addedYMin = min(addedYMin, y)
        }
      }
    }
    XCTAssertGreaterThan(addedYMin, underlined.heightDots / 2)
  }

  func testAlignmentAndBold() throws {
    let left = try CoreTextRasterizer.renderToBytes(
      text: "HI",
      config: try RasterTextConfig(widthDots: 384, fontSize: 28, bold: false, underline: false, invert: false, align: 0, lineSpacing: 1.15)
    )
    let center = try CoreTextRasterizer.renderToBytes(
      text: "HI",
      config: try RasterTextConfig(widthDots: 384, fontSize: 28, bold: false, underline: false, invert: false, align: 1, lineSpacing: 1.15)
    )
    let right = try CoreTextRasterizer.renderToBytes(
      text: "HI",
      config: try RasterTextConfig(widthDots: 384, fontSize: 28, bold: false, underline: false, invert: false, align: 2, lineSpacing: 1.15)
    )

    XCTAssertLessThan(centroidX(left), 60)
    XCTAssertGreaterThan(centroidX(center), 150)
    XCTAssertLessThan(centroidX(center), 234)
    XCTAssertGreaterThan(centroidX(right), 320)

    let regular = try CoreTextRasterizer.renderToBytes(
      text: "TOKO MAJU",
      config: try RasterTextConfig(widthDots: 384, fontSize: 32, bold: false, underline: false, invert: false, align: 0, lineSpacing: 1.15)
    )
    let bold = try CoreTextRasterizer.renderToBytes(
      text: "TOKO MAJU",
      config: try RasterTextConfig(widthDots: 384, fontSize: 32, bold: true, underline: false, invert: false, align: 0, lineSpacing: 1.15)
    )
    XCTAssertGreaterThan(blackPixelCount(bold), blackPixelCount(regular))
  }

  func testInvertAndNonByteAlignedPadding() throws {
    let config = try RasterTextConfig(
      widthDots: 100, fontSize: 24, bold: false, underline: false, invert: true, align: 1, lineSpacing: 1.15
    )
    let raster = try CoreTextRasterizer.renderToBytes(text: "INV", config: config)
    XCTAssertEqual(raster.widthBytes, 13)

    let totalPixels = raster.widthDots * raster.heightDots
    let black = blackPixelCount(raster)
    XCTAssertGreaterThan(black, totalPixels / 2)
    XCTAssertLessThan(black, totalPixels)

    for y in 0..<raster.heightDots {
      let lastByte = raster.data[y * raster.widthBytes + (raster.widthBytes - 1)]
      XCTAssertEqual(lastByte & 0x0F, 0, "Unused trailing bits beyond widthDots must remain 0")
    }
  }

  func testMultilingualArabicRtlAndColorEmojiBayerDithering() throws {
    let multi = "コーヒー 350円\n拿铁咖啡 25元\n아메리카노 4,500원\nकॉफी ₹150\nกาแฟเย็น 60 บาท\nقهوة عربية ١٥ ريال\n☕🎉"
    let multiRaster = try CoreTextRasterizer.renderToBytes(
      text: multi,
      config: try RasterTextConfig(widthDots: 384, fontSize: 24, bold: false, underline: false, invert: false, align: 0, lineSpacing: 1.15)
    )
    XCTAssertGreaterThan(multiRaster.heightDots, 150)
    XCTAssertGreaterThan(blackPixelCount(multiRaster), 1000)

    // Physical left vs right alignment for Arabic RTL text
    let arLeft = try CoreTextRasterizer.renderToBytes(
      text: "قهوة",
      config: try RasterTextConfig(widthDots: 384, fontSize: 28, bold: false, underline: false, invert: false, align: 0, lineSpacing: 1.15)
    )
    let arRight = try CoreTextRasterizer.renderToBytes(
      text: "قهوة",
      config: try RasterTextConfig(widthDots: 384, fontSize: 28, bold: false, underline: false, invert: false, align: 2, lineSpacing: 1.15)
    )
    XCTAssertLessThan(centroidX(arLeft), 100)
    XCTAssertGreaterThan(centroidX(arRight), 280)

    // Color Emoji Bayer dithering: yellow circle & smiling face stay visible halftone (not invisible, not solid blob)
    let emojiConfig = try RasterTextConfig(
      widthDots: 128, fontSize: 48, bold: false, underline: false, invert: false, align: 1, lineSpacing: 1.15
    )
    let yellow = try CoreTextRasterizer.renderToBytes(text: "🟡", config: emojiConfig)
    let yellowInk = blackPixelCount(yellow)
    let yellowBounds = inkBounds(yellow)
    let yellowArea = max(1, (yellowBounds.maxX - yellowBounds.minX + 1) * (yellowBounds.maxY - yellowBounds.minY + 1))
    let yellowDensity = Double(yellowInk) / Double(yellowArea)
    XCTAssertGreaterThan(yellowInk, 300)
    XCTAssertGreaterThan(yellowDensity, 0.20)
    XCTAssertLessThan(yellowDensity, 0.75)

    let smile = try CoreTextRasterizer.renderToBytes(text: "😀", config: emojiConfig)
    let smileInk = blackPixelCount(smile)
    let smileBounds = inkBounds(smile)
    let smileArea = max(1, (smileBounds.maxX - smileBounds.minX + 1) * (smileBounds.maxY - smileBounds.minY + 1))
    let smileDensity = Double(smileInk) / Double(smileArea)
    XCTAssertGreaterThan(smileInk, 300)
    XCTAssertGreaterThan(smileDensity, 0.25)
    XCTAssertLessThan(smileDensity, 0.85)
  }

  func testTrailingNewlinesAndCrlfParity() throws {
    let config = try RasterTextConfig(
      widthDots: 384, fontSize: 32, bold: false, underline: false, invert: false, align: 0, lineSpacing: 1.15
    )
    let empty = try CoreTextRasterizer.renderToBytes(text: "", config: config)
    let oneLine = try CoreTextRasterizer.renderToBytes(text: "Line 1", config: config)
    let trailing1 = try CoreTextRasterizer.renderToBytes(text: "Line 1\n", config: config)
    let trailing2 = try CoreTextRasterizer.renderToBytes(text: "Line 1\n\n", config: config)
    let trailing3 = try CoreTextRasterizer.renderToBytes(text: "Line 1\n\n\n", config: config)
    let twoLines = try CoreTextRasterizer.renderToBytes(text: "Line 1\nLine 2", config: config)
    let threeLines = try CoreTextRasterizer.renderToBytes(text: "Line 1\nLine 2\nLine 3", config: config)
    let fourLines = try CoreTextRasterizer.renderToBytes(text: "Line 1\nLine 2\nLine 3\nLine 4", config: config)
    let twoLinesCrlf = try CoreTextRasterizer.renderToBytes(text: "Line 1\r\nLine 2", config: config)

    XCTAssertEqual(blackPixelCount(empty), 0)
    XCTAssertEqual(empty.heightDots, oneLine.heightDots)
    XCTAssertEqual(twoLines.heightDots, twoLinesCrlf.heightDots)
    XCTAssertLessThanOrEqual(abs(trailing1.heightDots - twoLines.heightDots), 2)
    XCTAssertLessThanOrEqual(abs(trailing2.heightDots - threeLines.heightDots), 2)
    XCTAssertLessThanOrEqual(abs(trailing3.heightDots - fourLines.heightDots), 2)
  }

  func testValidationClampingAndOomGuards() throws {
    XCTAssertThrowsError(
      try RasterTextConfig(widthDots: .nan, fontSize: 24, bold: false, underline: false, invert: false, align: 0, lineSpacing: 1.15)
    ) { error in
      XCTAssertEqual(error as? RasterTextError, .nonFiniteArgument(name: "widthDots"))
    }

    // Huge finite Doubles clamp safely without Int conversion traps
    let huge = try RasterTextConfig(widthDots: 1e30, fontSize: 1e30, bold: false, underline: false, invert: false, align: 1e30, lineSpacing: 1e30)
    XCTAssertEqual(huge.widthDots, 2048)
    XCTAssertEqual(huge.fontSize, 160)
    XCTAssertEqual(huge.lineSpacing, 3.0)
    XCTAssertEqual(huge.alignment, .left)

    let tiny = try RasterTextConfig(widthDots: -1e30, fontSize: -1e30, bold: false, underline: false, invert: false, align: -1e30, lineSpacing: -1e30)
    XCTAssertEqual(tiny.widthDots, 8)
    XCTAssertEqual(tiny.fontSize, 8)
    XCTAssertEqual(tiny.lineSpacing, 0.8)
    XCTAssertEqual(tiny.alignment, .left)

    let normalCfg = try RasterTextConfig(widthDots: 384, fontSize: 24, bold: false, underline: false, invert: false, align: 0, lineSpacing: 1.15)
    XCTAssertThrowsError(
      try CoreTextRasterizer.prepareLayout(text: String(repeating: "A", count: 70_000), config: normalCfg)
    ) { error in
      if case .textTooLong = (error as? RasterTextError) {
        // Expected
      } else {
        XCTFail("Expected textTooLong, got \(error)")
      }
    }

    let tallCfg = try RasterTextConfig(widthDots: 2048, fontSize: 160, bold: false, underline: false, invert: false, align: 0, lineSpacing: 3.0)
    let tallText = Array(repeating: "W", count: 80).joined(separator: "\n")
    XCTAssertThrowsError(try CoreTextRasterizer.prepareLayout(text: tallText, config: tallCfg)) { error in
      if case .canvasTooTall = (error as? RasterTextError) {
        // Expected
      } else {
        XCTFail("Expected canvasTooTall, got \(error)")
      }
    }
  }

  func testNitroTextRendererPromiseAndArrayBufferBridge() throws {
    let renderer = TextRenderer()
    let options = NativeRasterTextOptions(
      widthDots: 384,
      fontSize: 24,
      bold: true,
      underline: false,
      invert: false,
      align: 1,
      lineSpacing: 1.15
    )

    let expectation = expectation(description: "Nitro TextRenderer Promise resolves")
    let promise = try renderer.renderText(text: "Hello iOS コーヒー 🟡", options: options)

    promise.then { result in
      XCTAssertEqual(result.widthDots, 384)
      XCTAssertEqual(result.widthBytes, 48)
      XCTAssertGreaterThan(result.heightDots, 10)
      XCTAssertEqual(result.data.size, Int(result.widthBytes) * Int(result.heightDots))

      var nonZero = 0
      let ptr = result.data.data
      for i in 0..<result.data.size where ptr[i] != 0 {
        nonZero += 1
      }
      XCTAssertGreaterThan(nonZero, 50)
      expectation.fulfill()
    }.catch { error in
      XCTFail("TextRenderer Promise rejected unexpectedly: \(error)")
      expectation.fulfill()
    }

    wait(for: [expectation], timeout: 5.0)
  }
}
