import CoreGraphics
import CoreText
import Foundation

/// Horizontal text alignment matching `NativeRasterTextOptions.align`.
internal enum RasterTextAlignment: Int, Sendable, Equatable {
  case left = 0
  case center = 1
  case right = 2

  init(rawCode: Double) {
    // Compare in Double domain so huge finite values (e.g. 1e30) never trap on Int(...) conversion.
    let truncated = rawCode.rounded(.towardZero)
    if truncated == 1.0 {
      self = .center
    } else if truncated == 2.0 {
      self = .right
    } else {
      self = .left
    }
  }

  var ctTextAlignment: CTTextAlignment {
    switch self {
    case .left:
      return .left
    case .center:
      return .center
    case .right:
      return .right
    }
  }
}

/// Structured errors formatted with `[ESCPOS_ERR:<code>]` so JS `toEscposError()`
/// maps them directly into `EscposError` codes (`INVALID_ARGUMENT`, `INVALID_IMAGE`).
internal enum RasterTextError: Error, LocalizedError, Sendable, Equatable {
  case nonFiniteArgument(name: String)
  case textTooLong(length: Int, limit: Int)
  case canvasTooTall(heightDots: Int, limit: Int)
  case bufferTooSmall(expected: Int, actual: Int)
  case contextAllocationFailed(widthDots: Int, heightDots: Int)

  var errorDescription: String? {
    switch self {
    case .nonFiniteArgument(let name):
      return "[ESCPOS_ERR:1] \(name) must be a finite number"
    case .textTooLong(let length, let limit):
      return "[ESCPOS_ERR:1] text length (\(length)) exceeds maximum of \(limit) UTF-16 code units"
    case .canvasTooTall(let heightDots, let limit):
      return "[ESCPOS_ERR:1] rendered text height (\(heightDots) dots) exceeds maximum of \(limit) dots"
    case .bufferTooSmall(let expected, let actual):
      return "[ESCPOS_ERR:3] destination raster buffer too small (expected \(expected) bytes, got \(actual))"
    case .contextAllocationFailed(let widthDots, let heightDots):
      return "[ESCPOS_ERR:3] failed to allocate CoreGraphics bitmap context (\(widthDots)x\(heightDots))"
    }
  }
}

/// Validated, immutable, `Sendable` configuration for CoreText raster rendering.
internal struct RasterTextConfig: Sendable, Equatable {
  internal enum Limits {
    static let widthRange: ClosedRange<Int> = 8...2048
    static let fontSizeRange: ClosedRange<CGFloat> = 8.0...160.0
    static let lineSpacingRange: ClosedRange<CGFloat> = 0.8...3.0
    static let verticalPadding: Int = 4
    /// Slightly above 128 so thin anti-aliased monochrome strokes remain crisp on thermal paper.
    static let lumaThreshold: UInt32 = 160
    /// Minimum RGB channel spread (`max - min`) to classify a pixel as chromatic (e.g. Color Emoji).
    static let chromaThreshold: UInt32 = 16
    /// 4x4 Bayer ordered dithering matrix scaled to `8..248` (`v * 16 + 8`) for chromatic pixels.
    static let bayer4x4: [[UInt32]] = [
      [8, 136, 40, 168],
      [200, 72, 232, 104],
      [56, 184, 24, 152],
      [248, 120, 216, 88],
    ]
    static let maxTextUtf16Length: Int = 65_536
    /// ~2 meters of continuous raster text at 203 DPI.
    static let maxHeightDots: Int = 16_384
    /// 16M pixels = 64 MB peak temporary RGBA buffer ceiling.
    static let maxPixelCount: Int = 16_777_216
  }

  let widthDots: Int
  let fontSize: CGFloat
  let bold: Bool
  let underline: Bool
  let invert: Bool
  let alignment: RasterTextAlignment
  let lineSpacing: CGFloat

  init(
    widthDots: Double,
    fontSize: Double,
    bold: Bool,
    underline: Bool,
    invert: Bool,
    align: Double,
    lineSpacing: Double
  ) throws {
    guard widthDots.isFinite else {
      throw RasterTextError.nonFiniteArgument(name: "widthDots")
    }
    guard fontSize.isFinite else {
      throw RasterTextError.nonFiniteArgument(name: "fontSize")
    }
    guard align.isFinite else {
      throw RasterTextError.nonFiniteArgument(name: "align")
    }
    guard lineSpacing.isFinite else {
      throw RasterTextError.nonFiniteArgument(name: "lineSpacing")
    }

    // Clamp in Double domain before converting to Int so huge finite values (e.g. 1e30)
    // can never trigger a Swift Int-conversion trap.
    let clampedWidthDouble = min(
      max(widthDots, Double(Limits.widthRange.lowerBound)),
      Double(Limits.widthRange.upperBound)
    )
    let clampedWidth = Int(clampedWidthDouble)
    let clampedFontSize = CGFloat(
      min(
        max(fontSize, Double(Limits.fontSizeRange.lowerBound)),
        Double(Limits.fontSizeRange.upperBound)
      )
    )
    let clampedLineSpacing = CGFloat(
      min(
        max(lineSpacing, Double(Limits.lineSpacingRange.lowerBound)),
        Double(Limits.lineSpacingRange.upperBound)
      )
    )

    self.widthDots = clampedWidth
    self.fontSize = clampedFontSize
    self.bold = bold
    self.underline = underline
    self.invert = invert
    self.alignment = RasterTextAlignment(rawCode: align)
    self.lineSpacing = clampedLineSpacing
  }
}

/// Pure CoreText + CoreGraphics rasterizer (zero UIKit dependency, thread-safe off main thread).
/// Renders arbitrary Unicode text (Latin, CJK, Korean, Devanagari, Thai, Arabic RTL, Emoji)
/// into MSB-first 1-bit monochrome rasters ready for ESC/POS `GS v 0`.
internal enum CoreTextRasterizer {
  internal struct PreparedLayout {
    let framesetter: CTFramesetter
    let widthDots: Int
    let heightDots: Int
    let widthBytes: Int
    let drawHeight: CGFloat
    let packedByteCount: Int
  }

  internal struct RenderedRaster: Sendable {
    let widthDots: Int
    let heightDots: Int
    let widthBytes: Int
    let data: [UInt8]
  }

  /// Measures text and computes validated raster dimensions without allocating the bitmap yet.
  static func prepareLayout(
    text: String,
    config: RasterTextConfig
  ) throws -> PreparedLayout {
    let utf16Length = text.utf16.count
    guard utf16Length <= RasterTextConfig.Limits.maxTextUtf16Length else {
      throw RasterTextError.textTooLong(
        length: utf16Length,
        limit: RasterTextConfig.Limits.maxTextUtf16Length
      )
    }

    let normalized = normalizeNewlines(text)
    let font = makeFont(size: config.fontSize, bold: config.bold)
    let attributedString = makeAttributedString(text: normalized, font: font, config: config)
    let framesetter = CTFramesetterCreateWithAttributedString(attributedString)

    let ascent = CTFontGetAscent(font)
    let descent = CTFontGetDescent(font)
    let leading = CTFontGetLeading(font)
    let singleLineHeight = max(1.0, (ascent + descent + leading) * config.lineSpacing)

    let contentHeight: CGFloat
    if normalized.isEmpty {
      contentHeight = singleLineHeight
    } else {
      let constraints = CGSize(
        width: CGFloat(config.widthDots),
        height: CGFloat.greatestFiniteMagnitude
      )
      let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
        framesetter,
        CFRange(location: 0, length: 0),
        nil,
        constraints,
        nil
      )

      // CoreText's suggested size already counts all newlines except a single final
      // trailing '\n'; add one line height when text ends with '\n' to match Android StaticLayout.
      let trailingExtraLine: CGFloat = normalized.hasSuffix("\n") ? singleLineHeight : 0.0
      if suggested.height <= 0 {
        contentHeight = singleLineHeight + trailingExtraLine
      } else {
        contentHeight = suggested.height + trailingExtraLine
      }
    }

    // Small safety margin prevents CTFramesetterCreateFrame from dropping the last line
    // or clipping deep descenders / Thai / Devanagari / Arabic diacritics.
    let descenderMargin = max(2.0, descent * 0.25)
    let drawHeight = ceil(contentHeight + descenderMargin)

    let maxAllowedHeight = min(
      RasterTextConfig.Limits.maxHeightDots,
      RasterTextConfig.Limits.maxPixelCount / config.widthDots
    )
    let totalHeightDouble = Double(drawHeight) + Double(RasterTextConfig.Limits.verticalPadding * 2)
    guard totalHeightDouble.isFinite, totalHeightDouble <= Double(maxAllowedHeight) else {
      let reportedHeight = totalHeightDouble.isFinite
        ? Int(min(totalHeightDouble, Double(Int.max / 2)))
        : maxAllowedHeight + 1
      throw RasterTextError.canvasTooTall(heightDots: reportedHeight, limit: maxAllowedHeight)
    }

    let heightDots = max(1, Int(drawHeight) + RasterTextConfig.Limits.verticalPadding * 2)

    let widthBytes = (config.widthDots + 7) / 8
    let packedByteCount = widthBytes * heightDots

    return PreparedLayout(
      framesetter: framesetter,
      widthDots: config.widthDots,
      heightDots: heightDots,
      widthBytes: widthBytes,
      drawHeight: drawHeight,
      packedByteCount: packedByteCount
    )
  }

  /// Renders a prepared layout directly into a caller-owned destination buffer
  /// (enabling zero-copy writes straight into Nitro's `ArrayBuffer`).
  static func rasterize(
    _ layout: PreparedLayout,
    config: RasterTextConfig,
    into destination: UnsafeMutableRawBufferPointer
  ) throws {
    guard destination.count >= layout.packedByteCount else {
      throw RasterTextError.bufferTooSmall(
        expected: layout.packedByteCount,
        actual: destination.count
      )
    }

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    // Deterministic [R, G, B, A] byte order across both arm64 and x86_64.
    let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

    guard let context = CGContext(
      data: nil,
      width: layout.widthDots,
      height: layout.heightDots,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: colorSpace,
      bitmapInfo: bitmapInfo
    ), let pixelBase = context.data else {
      throw RasterTextError.contextAllocationFailed(
        widthDots: layout.widthDots,
        heightDots: layout.heightDots
      )
    }

    // Keep vector strokes anti-aliased for thresholding, but disable LCD font smoothing
    // which introduces uneven subpixel tinting on 1-bit thermal paper.
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)
    context.setAllowsFontSmoothing(false)
    context.setShouldSmoothFonts(false)
    context.setAllowsFontSubpixelPositioning(true)
    context.setShouldSubpixelPositionFonts(true)
    context.textMatrix = .identity

    // Fill background (black when inverted, white otherwise).
    let bgComponent: CGFloat = config.invert ? 0.0 : 1.0
    context.setFillColor(red: bgComponent, green: bgComponent, blue: bgComponent, alpha: 1.0)
    context.fill(CGRect(x: 0, y: 0, width: layout.widthDots, height: layout.heightDots))

    // In CGBitmapContext, memory row 0 maps to the TOP of the canvas (y = height - 1).
    // Standard unflipped CoreText coordinates draw line 1 near the top of `frameRect`
    // downward, producing right-side-up top-to-bottom scanlines for ESC/POS GS v 0.
    let frameRect = CGRect(
      x: 0,
      y: CGFloat(RasterTextConfig.Limits.verticalPadding),
      width: CGFloat(layout.widthDots),
      height: layout.drawHeight
    )
    let path = CGPath(rect: frameRect, transform: nil)
    let frame = CTFramesetterCreateFrame(
      layout.framesetter,
      CFRange(location: 0, length: 0),
      path,
      nil
    )
    CTFrameDraw(frame, context)

    // Always use `context.bytesPerRow` because CoreGraphics may pad row strides to 16/64 bytes.
    let srcBytesPerRow = context.bytesPerRow
    let srcPtr = pixelBase.assumingMemoryBound(to: UInt8.self)
    guard let dstRaw = destination.baseAddress else {
      throw RasterTextError.bufferTooSmall(expected: layout.packedByteCount, actual: 0)
    }
    let dstPtr = dstRaw.assumingMemoryBound(to: UInt8.self)

    let widthDots = layout.widthDots
    let heightDots = layout.heightDots
    let widthBytes = layout.widthBytes
    let threshold = RasterTextConfig.Limits.lumaThreshold
    let chromaThreshold = RasterTextConfig.Limits.chromaThreshold
    let bayer = RasterTextConfig.Limits.bayer4x4

    for y in 0..<heightDots {
      let rowSrc = srcPtr.advanced(by: y * srcBytesPerRow)
      let rowDst = dstPtr.advanced(by: y * widthBytes)
      let bayerRow = bayer[y & 3]

      for byteIdx in 0..<widthBytes {
        let baseX = byteIdx << 3
        let remaining = min(8, widthDots - baseX)
        var packedByte: UInt8 = 0

        for bit in 0..<remaining {
          let x = baseX + bit
          let pixelOffset = x << 2
          let r = UInt32(rowSrc[pixelOffset])
          let g = UInt32(rowSrc[pixelOffset + 1])
          let b = UInt32(rowSrc[pixelOffset + 2])
          // ITU-R BT.601 luma, identical to Android TextRenderer.kt.
          let luma = (77 &* r &+ 150 &* g &+ 29 &* b) >> 8
          let maxCh = max(r, max(g, b))
          let minCh = min(r, min(g, b))
          let chroma = maxCh &- minCh

          let isBlack: Bool
          if chroma > chromaThreshold {
            // Color Emoji / chromatic pixels: apply chroma-boosted 4x4 Bayer dithering so
            // bright saturated emojis (e.g. yellow circles/faces) remain recognizable with
            // distinct shading instead of disappearing (>160) or collapsing into a solid blob.
            let effectiveLuma = luma > (chroma >> 2) ? (luma &- (chroma >> 2)) : 0
            isBlack = effectiveLuma < bayerRow[x & 3]
          } else {
            isBlack = luma < threshold
          }

          if isBlack {
            packedByte |= UInt8(0x80 >> bit)
          }
        }

        rowDst[byteIdx] = packedByte
      }
    }
  }

  /// Convenience helper for pure-Swift callers and unit tests.
  static func renderToBytes(
    text: String,
    config: RasterTextConfig
  ) throws -> RenderedRaster {
    let layout = try prepareLayout(text: text, config: config)
    var bytes = [UInt8](repeating: 0, count: layout.packedByteCount)
    try bytes.withUnsafeMutableBytes { rawBuffer in
      try rasterize(layout, config: config, into: rawBuffer)
    }
    return RenderedRaster(
      widthDots: layout.widthDots,
      heightDots: layout.heightDots,
      widthBytes: layout.widthBytes,
      data: bytes
    )
  }

  // MARK: - Private Helpers

  private static func normalizeNewlines(_ text: String) -> String {
    guard text.contains("\r") else {
      return text
    }
    return text
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
  }

  private static func makeFont(size: CGFloat, bold: Bool) -> CTFont {
    let baseFont = CTFontCreateUIFontForLanguage(.system, size, nil)
      ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)

    guard bold else {
      return baseFont
    }

    if let boldFont = CTFontCreateCopyWithSymbolicTraits(
      baseFont,
      size,
      nil,
      .boldTrait,
      .boldTrait
    ) {
      return boldFont
    }

    // Fallback via numeric weight trait if symbolic trait lookup returns nil.
    let traits: [CFString: Any] = [kCTFontWeightTrait: 0.4 as CGFloat]
    let attributes: [CFString: Any] = [kCTFontTraitsAttribute: traits]
    let descriptor = CTFontDescriptorCreateCopyWithAttributes(
      CTFontCopyFontDescriptor(baseFont),
      attributes as CFDictionary
    )
    return CTFontCreateWithFontDescriptor(descriptor, size, nil)
  }

  private static func makeParagraphStyle(config: RasterTextConfig) -> CTParagraphStyle {
    var alignment = config.alignment.ctTextAlignment
    var lineBreakMode = CTLineBreakMode.byWordWrapping
    var lineHeightMultiple = config.lineSpacing

    return withUnsafePointer(to: &alignment) { alignPtr in
      withUnsafePointer(to: &lineBreakMode) { breakPtr in
        withUnsafePointer(to: &lineHeightMultiple) { spacingPtr in
          let settings: [CTParagraphStyleSetting] = [
            CTParagraphStyleSetting(
              spec: .alignment,
              valueSize: MemoryLayout<CTTextAlignment>.size,
              value: alignPtr
            ),
            CTParagraphStyleSetting(
              spec: .lineBreakMode,
              valueSize: MemoryLayout<CTLineBreakMode>.size,
              value: breakPtr
            ),
            CTParagraphStyleSetting(
              spec: .lineHeightMultiple,
              valueSize: MemoryLayout<CGFloat>.size,
              value: spacingPtr
            ),
          ]
          return CTParagraphStyleCreate(settings, settings.count)
        }
      }
    }
  }

  private static func makeAttributedString(
    text: String,
    font: CTFont,
    config: RasterTextConfig
  ) -> CFAttributedString {
    let fgComponent: CGFloat = config.invert ? 1.0 : 0.0
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let components: [CGFloat] = [fgComponent, fgComponent, fgComponent, 1.0]
    let foregroundColor = CGColor(colorSpace: colorSpace, components: components)

    var attributes: [CFString: Any] = [
      kCTFontAttributeName: font,
      kCTParagraphStyleAttributeName: makeParagraphStyle(config: config),
    ]
    if let foregroundColor {
      attributes[kCTForegroundColorAttributeName] = foregroundColor
    }
    if config.underline {
      attributes[kCTUnderlineStyleAttributeName] = NSNumber(value: CTUnderlineStyle.single.rawValue)
    }

    return CFAttributedStringCreate(
      kCFAllocatorDefault,
      text as CFString,
      attributes as CFDictionary
    )
  }
}
