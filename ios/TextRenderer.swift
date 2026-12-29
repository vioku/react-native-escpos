import Foundation
import NitroModules

/// Renders arbitrary Unicode text (CJK, Korean, Hindi/Devanagari, Thai, Arabic RTL, Emoji)
/// using Apple's native CoreText + CoreGraphics pipeline into a crisp 1-bit packed
/// monochrome raster ready for `Escpos.encodeRaster()` (`GS v 0`).
final class TextRenderer: HybridTextRendererSpec {
  override init() {
    super.init()
  }

  func renderText(
    text: String,
    options: NativeRasterTextOptions
  ) throws -> Promise<NativeRenderedTextRaster> {
    // Extract Sendable primitives synchronously so the C++ options struct
    // is never captured across the async concurrency boundary.
    let widthDots = options.widthDots
    let fontSize = options.fontSize
    let bold = options.bold
    let underline = options.underline
    let invert = options.invert
    let align = options.align
    let lineSpacing = options.lineSpacing

    return Promise.async {
      do {
        let config = try RasterTextConfig(
          widthDots: widthDots,
          fontSize: fontSize,
          bold: bold,
          underline: underline,
          invert: invert,
          align: align,
          lineSpacing: lineSpacing
        )

        let layout = try CoreTextRasterizer.prepareLayout(text: text, config: config)
        let buffer = ArrayBuffer.allocate(size: layout.packedByteCount)
        let destination = UnsafeMutableRawBufferPointer(
          start: buffer.data,
          count: layout.packedByteCount
        )
        try CoreTextRasterizer.rasterize(layout, config: config, into: destination)

        return NativeRenderedTextRaster(
          widthDots: Double(layout.widthDots),
          heightDots: Double(layout.heightDots),
          widthBytes: Double(layout.widthBytes),
          data: buffer
        )
      } catch let error as RasterTextError {
        throw RuntimeError.error(
          withMessage: error.errorDescription ?? "[ESCPOS_ERR:3] CoreText rendering failed"
        )
      } catch {
        throw RuntimeError.error(
          withMessage: "[ESCPOS_ERR:99] unexpected CoreText rendering error: \(error.localizedDescription)"
        )
      }
    }
  }
}
