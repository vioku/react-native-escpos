package com.margelo.nitro.vioku.reactnativeescpos

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import com.facebook.proguard.annotations.DoNotStrip
import com.margelo.nitro.core.ArrayBuffer
import com.margelo.nitro.core.Promise
import kotlin.math.max

/**
 * Renders arbitrary Unicode text (CJK, Korean, Hindi/Devanagari, Thai, Arabic RTL, Emoji)
 * using Android's native HarfBuzz/FreeType `StaticLayout` into a crisp 1-bit packed
 * monochrome raster ready for `Escpos.encodeRaster()` (`GS v 0`).
 */
@DoNotStrip
class TextRenderer : HybridTextRendererSpec() {
  override fun renderText(
    text: String,
    options: NativeRasterTextOptions
  ): Promise<NativeRenderedTextRaster> {
    return Promise.async {
      val widthDots = options.widthDots.toInt().coerceIn(8, 2048)
      val fontSize = options.fontSize.toFloat().coerceIn(8f, 160f)
      val lineSpacing = options.lineSpacing.toFloat().coerceIn(0.8f, 3.0f)

      val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = if (options.invert) Color.WHITE else Color.BLACK
        textSize = fontSize
        typeface = if (options.bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
        isUnderlineText = options.underline
      }

      val alignment = when (options.align.toInt()) {
        1 -> Layout.Alignment.ALIGN_CENTER
        2 -> Layout.Alignment.ALIGN_OPPOSITE
        else -> Layout.Alignment.ALIGN_NORMAL
      }

      val paddingV = 4
      val layout = StaticLayout.Builder
        .obtain(text, 0, text.length, paint, widthDots)
        .setAlignment(alignment)
        .setLineSpacing(0f, lineSpacing)
        .setIncludePad(true)
        .build()

      val heightDots = max(1, layout.height + paddingV * 2)
      val bitmap = Bitmap.createBitmap(widthDots, heightDots, Bitmap.Config.ARGB_8888)
      try {
        val canvas = Canvas(bitmap)
        canvas.drawColor(if (options.invert) Color.BLACK else Color.WHITE)
        canvas.save()
        canvas.translate(0f, paddingV.toFloat())
        layout.draw(canvas)
        canvas.restore()

        val rowPixels = IntArray(widthDots)
        val widthBytes = (widthDots + 7) / 8
        val packed = ByteArray(widthBytes * heightDots)

        // Threshold slightly above 128 (160) keeps thin anti-aliased strokes crisp on thermal paper.
        val threshold = 160
        for (y in 0 until heightDots) {
          bitmap.getPixels(rowPixels, 0, widthDots, 0, y, widthDots, 1)
          val rowDst = y * widthBytes
          for (x in 0 until widthDots) {
            val argb = rowPixels[x]
            val r = (argb shr 16) and 0xFF
            val g = (argb shr 8) and 0xFF
            val b = argb and 0xFF
            val luma = (77 * r + 150 * g + 29 * b) shr 8
            if (luma < threshold) {
              val byteIdx = rowDst + (x shr 3)
              val bitMask = 0x80 ushr (x and 7)
              packed[byteIdx] = (packed[byteIdx].toInt() or bitMask).toByte()
            }
          }
        }

        NativeRenderedTextRaster(
          widthDots = widthDots.toDouble(),
          heightDots = heightDots.toDouble(),
          widthBytes = widthBytes.toDouble(),
          data = ArrayBuffer.copy(packed)
        )
      } finally {
        bitmap.recycle()
      }
    }
  }
}
