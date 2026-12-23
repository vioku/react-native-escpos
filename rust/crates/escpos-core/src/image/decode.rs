//! Image decoding (base64, PNG, JPEG) into uniform 8-bit RGBA buffers.

use std::io::Cursor;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use png::{ColorType, Transformations};
use zune_jpeg::JpegDecoder;
use zune_jpeg::zune_core::colorspace::ColorSpace;
use zune_jpeg::zune_core::options::DecoderOptions;

use crate::error::{Error, Result};

const PNG_MAGIC: [u8; 8] = [0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A];
const MAX_DIMENSION: u32 = 8192;

/// Decoded 8-bit RGBA image (`data.len() == width * height * 4`).
#[derive(Debug, Clone)]
pub(crate) struct RgbaImage {
    pub(crate) width: u32,
    pub(crate) height: u32,
    pub(crate) data: Vec<u8>,
}

/// Decodes a base64 string (optionally prefixed with `data:image/...;base64,`) into raw bytes.
pub(crate) fn decode_base64(input: &str) -> Result<Vec<u8>> {
    let trimmed = input.trim();
    let payload = if let Some(idx) = trimmed.find(";base64,") {
        &trimmed[idx + ";base64,".len()..]
    } else {
        trimmed
    };

    if payload.is_empty() {
        return Err(Error::invalid_image("base64 image payload is empty"));
    }

    // Strip embedded whitespace/newlines common in multi-line base64 payloads.
    let cleaned: String = payload
        .chars()
        .filter(|c| !c.is_ascii_whitespace())
        .collect();
    STANDARD
        .decode(cleaned.as_bytes())
        .map_err(|err| Error::invalid_image(format!("invalid base64 image data: {err}")))
}

/// Decodes raw PNG or JPEG bytes into an [`RgbaImage`].
pub(crate) fn decode_bytes(bytes: &[u8]) -> Result<RgbaImage> {
    if bytes.is_empty() {
        return Err(Error::invalid_image("image bytes are empty"));
    }

    if bytes.len() >= PNG_MAGIC.len() && bytes[..PNG_MAGIC.len()] == PNG_MAGIC {
        decode_png(bytes)
    } else if bytes.len() >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8 {
        decode_jpeg(bytes)
    } else {
        Err(Error::invalid_image(
            "unsupported image format (expected PNG or JPEG)",
        ))
    }
}

fn validate_dimensions(width: u32, height: u32) -> Result<()> {
    if width == 0 || height == 0 {
        return Err(Error::invalid_image("image dimensions must be non-zero"));
    }
    if width > MAX_DIMENSION || height > MAX_DIMENSION {
        return Err(Error::invalid_image(format!(
            "image dimensions {width}x{height} exceed maximum {MAX_DIMENSION}x{MAX_DIMENSION}"
        )));
    }
    Ok(())
}

fn decode_png(bytes: &[u8]) -> Result<RgbaImage> {
    let mut decoder = png::Decoder::new(Cursor::new(bytes));
    decoder.set_transformations(
        Transformations::EXPAND | Transformations::STRIP_16 | Transformations::ALPHA,
    );

    let mut reader = decoder
        .read_info()
        .map_err(|err| Error::invalid_image(format!("failed to read PNG header: {err}")))?;

    // Validate header dimensions BEFORE allocating output buffer to prevent OOM on huge/malicious PNGs.
    validate_dimensions(reader.info().width, reader.info().height)?;

    let mut buf = vec![0u8; reader.output_buffer_size()];
    let info = reader
        .next_frame(&mut buf)
        .map_err(|err| Error::invalid_image(format!("failed to decode PNG frame: {err}")))?;

    validate_dimensions(info.width, info.height)?;

    let raw = &buf[..info.buffer_size()];
    let pixel_count = usize::try_from(info.width)
        .ok()
        .and_then(|w| {
            usize::try_from(info.height)
                .ok()
                .and_then(|h| w.checked_mul(h))
        })
        .ok_or_else(|| Error::invalid_image("PNG dimensions overflow"))?;

    let data = match info.color_type {
        ColorType::Rgba => raw.to_vec(),
        ColorType::Rgb => {
            let mut out = Vec::with_capacity(pixel_count * 4);
            for chunk in raw.as_chunks::<3>().0 {
                out.extend_from_slice(&[chunk[0], chunk[1], chunk[2], 255]);
            }
            out
        }
        ColorType::GrayscaleAlpha => {
            let mut out = Vec::with_capacity(pixel_count * 4);
            for chunk in raw.as_chunks::<2>().0 {
                out.extend_from_slice(&[chunk[0], chunk[0], chunk[0], chunk[1]]);
            }
            out
        }
        ColorType::Grayscale => {
            let mut out = Vec::with_capacity(pixel_count * 4);
            for &g in raw {
                out.extend_from_slice(&[g, g, g, 255]);
            }
            out
        }
        ColorType::Indexed => {
            return Err(Error::invalid_image(
                "unexpected indexed PNG after EXPAND transformation",
            ));
        }
    };

    Ok(RgbaImage {
        width: info.width,
        height: info.height,
        data,
    })
}

fn decode_jpeg(bytes: &[u8]) -> Result<RgbaImage> {
    let options = DecoderOptions::default().jpeg_set_out_colorspace(ColorSpace::RGBA);
    let mut decoder = JpegDecoder::new_with_options(bytes, options);

    decoder
        .decode_headers()
        .map_err(|err| Error::invalid_image(format!("failed to read JPEG header: {err:?}")))?;

    let info = decoder
        .info()
        .ok_or_else(|| Error::invalid_image("missing JPEG header info"))?;
    let width = u32::from(info.width);
    let height = u32::from(info.height);
    validate_dimensions(width, height)?;

    let pixels = decoder
        .decode()
        .map_err(|err| Error::invalid_image(format!("failed to decode JPEG: {err:?}")))?;

    let out_cs = decoder.get_output_colorspace().unwrap_or(ColorSpace::RGBA);
    let data = match out_cs {
        ColorSpace::RGBA => pixels,
        ColorSpace::RGB => {
            let mut out = Vec::with_capacity((pixels.len() / 3) * 4);
            for chunk in pixels.as_chunks::<3>().0 {
                out.extend_from_slice(&[chunk[0], chunk[1], chunk[2], 255]);
            }
            out
        }
        ColorSpace::Luma => {
            let mut out = Vec::with_capacity(pixels.len() * 4);
            for &g in &pixels {
                out.extend_from_slice(&[g, g, g, 255]);
            }
            out
        }
        other => {
            return Err(Error::invalid_image(format!(
                "unsupported JPEG output colorspace: {other:?}"
            )));
        }
    };

    Ok(RgbaImage {
        width,
        height,
        data,
    })
}
