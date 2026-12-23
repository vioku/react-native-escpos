//! Image decoding, dithering, caching ([`RasterImage`]), and ESC/POS / TSC raster encoding.

mod decode;
mod process;
mod raster;

use crate::error::Result;
use crate::escpos::command::Align;
use crate::escpos::hardware::CutOptions;
use crate::paper::PaperConfig;

pub use raster::DEFAULT_MAX_BAND_HEIGHT;

/// Input source for image decoding.
#[derive(Debug, Clone, Copy)]
pub enum ImageSource<'a> {
    /// Raw encoded PNG or JPEG bytes.
    Bytes(&'a [u8]),
    /// Base64-encoded PNG or JPEG string (optionally with a `data:image/...;base64,` prefix).
    Base64(&'a str),
}

/// Monochrome dithering algorithm.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum DitherMode {
    /// Simple luminance threshold cutoff.
    Threshold,
    /// Floyd–Steinberg error diffusion (good for photos/gradients).
    #[default]
    FloydSteinberg,
    /// Atkinson error diffusion (high-contrast, crisp on thermal paper).
    Atkinson,
}

/// Background color used when compositing transparent PNG pixels.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum AlphaBackground {
    /// Composite transparent pixels onto white (default — prevents black boxes).
    #[default]
    White,
    /// Composite transparent pixels onto black.
    Black,
}

/// Options for preparing and encoding an image.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ImageOptions {
    /// Target width in dots (defaults to `paper.dots_per_line()`).
    pub width: Option<u16>,
    /// Horizontal alignment for ESC/POS output (default: [`Align::Center`]).
    pub align: Align,
    /// Dithering algorithm (default: [`DitherMode::FloydSteinberg`]).
    pub dither: DitherMode,
    /// Luminance threshold in `0..=255` (default: `128`).
    pub threshold: u8,
    /// Paper width configuration (default: [`PaperConfig::Mm58`]).
    pub paper: PaperConfig,
    /// Maximum dots per ESC/POS `GS v 0` band (`0` disables banding; default: `256`).
    pub max_band_height: u16,
    /// Alpha compositing background for PNG images (default: [`AlphaBackground::White`]).
    pub background: AlphaBackground,
    /// Optional paper cut appended after ESC/POS raster output.
    pub cut: Option<CutOptions>,
}

impl Default for ImageOptions {
    fn default() -> Self {
        Self {
            width: None,
            align: Align::Center,
            dither: DitherMode::FloydSteinberg,
            threshold: 128,
            paper: PaperConfig::default(),
            max_band_height: DEFAULT_MAX_BAND_HEIGHT,
            background: AlphaBackground::White,
            cut: None,
        }
    }
}

/// TSC `BITMAP` draw mode (`0 = OVERWRITE`, `1 = OR`, `2 = XOR`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
#[repr(u8)]
pub enum TscBitmapMode {
    /// Overwrite existing pixels (`0`, default).
    #[default]
    Overwrite = 0,
    /// Logical OR with existing pixels (`1`).
    Or = 1,
    /// Logical XOR with existing pixels (`2`).
    Xor = 2,
}

/// Pre-decoded, resized, and dithered 1-bit monochrome raster bitmap.
///
/// Designed to be created once via [`prepare_image`] (e.g. for a store logo) and
/// reused cheaply across receipts without re-decoding or re-dithering.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RasterImage {
    pub(crate) width_dots: u16,
    pub(crate) height_dots: u16,
    pub(crate) width_bytes: u16,
    /// 1-bit MSB-first packed pixels (`1` = black dot, `0` = white dot).
    pub(crate) data: Vec<u8>,
}

impl RasterImage {
    /// Constructs a [`RasterImage`] from validated pre-packed 1-bit pixel bytes.
    pub fn from_packed(
        width_dots: u16,
        height_dots: u16,
        width_bytes: u16,
        data: Vec<u8>,
    ) -> Result<Self> {
        let expected_stride = width_dots.div_ceil(8);
        if width_dots == 0 || height_dots == 0 || width_bytes != expected_stride {
            return Err(crate::error::Error::invalid_image(
                "invalid packed raster dimensions",
            ));
        }
        let expected_len = usize::from(width_bytes).saturating_mul(usize::from(height_dots));
        if data.len() != expected_len {
            return Err(crate::error::Error::invalid_image(format!(
                "packed raster data length {} does not match expected {expected_len}",
                data.len()
            )));
        }
        Ok(Self {
            width_dots,
            height_dots,
            width_bytes,
            data,
        })
    }

    /// Width of the raster image in dots.
    #[must_use]
    pub const fn width_dots(&self) -> u16 {
        self.width_dots
    }

    /// Height of the raster image in dots.
    #[must_use]
    pub const fn height_dots(&self) -> u16 {
        self.height_dots
    }

    /// Row stride in bytes (`ceil(width_dots / 8)`).
    #[must_use]
    pub const fn width_bytes(&self) -> u16 {
        self.width_bytes
    }

    /// Raw packed 1-bit bitmap data (`1` = black dot, `0` = white dot).
    #[must_use]
    pub fn data(&self) -> &[u8] {
        &self.data
    }

    /// Consumes this `RasterImage` and returns its owned packed pixel buffer without copying.
    #[must_use]
    pub fn into_data(self) -> Vec<u8> {
        self.data
    }

    /// Encodes this cached bitmap into ESC/POS `GS v 0` raster commands.
    #[must_use]
    pub fn to_escpos_bytes(
        &self,
        align: Align,
        max_band_height: u16,
        cut_options: Option<CutOptions>,
    ) -> Vec<u8> {
        raster::encode_escpos_raster(self, align, max_band_height, cut_options)
    }

    /// Encodes this cached bitmap into a TSC `BITMAP` command.
    #[must_use]
    pub fn to_tsc_bitmap_bytes(&self, x: u16, y: u16, mode: TscBitmapMode) -> Vec<u8> {
        raster::encode_tsc_bitmap(self, x, y, mode)
    }
}

/// Decodes, composites alpha, scales, and dithers `source` into a reusable [`RasterImage`].
pub fn prepare_image(source: ImageSource<'_>, options: &ImageOptions) -> Result<RasterImage> {
    options.paper.validate()?;
    let target_width = options
        .width
        .unwrap_or_else(|| options.paper.dots_per_line());

    let owned_bytes;
    let raw_bytes = match source {
        ImageSource::Bytes(bytes) => bytes,
        ImageSource::Base64(encoded) => {
            owned_bytes = decode::decode_base64(encoded)?;
            &owned_bytes
        }
    };

    let rgba = decode::decode_bytes(raw_bytes)?;
    process::process_to_raster(
        &rgba,
        target_width,
        options.dither,
        options.threshold,
        options.background,
    )
}

/// Encodes a pre-packed 1-bit raster byte slice directly into ESC/POS `GS v 0` bytes without copying.
pub fn encode_escpos_raster_slice(
    data: &[u8],
    width_dots: u16,
    height_dots: u16,
    width_bytes: u16,
    align: Align,
    max_band_height: u16,
    cut_options: Option<CutOptions>,
) -> Result<Vec<u8>> {
    let expected_stride = width_dots.div_ceil(8);
    if width_dots == 0 || height_dots == 0 || width_bytes != expected_stride {
        return Err(crate::error::Error::invalid_image(
            "invalid packed raster dimensions",
        ));
    }
    let expected_len = usize::from(width_bytes).saturating_mul(usize::from(height_dots));
    if data.len() != expected_len {
        return Err(crate::error::Error::invalid_image(format!(
            "packed raster data length {} does not match expected {expected_len}",
            data.len()
        )));
    }
    Ok(raster::encode_escpos_raster_raw(
        data,
        height_dots,
        width_bytes,
        align,
        max_band_height,
        cut_options,
    ))
}

/// Decodes and encodes `source` directly into ESC/POS `GS v 0` raster bytes.
pub fn encode_escpos_image(source: ImageSource<'_>, options: &ImageOptions) -> Result<Vec<u8>> {
    let raster = prepare_image(source, options)?;
    Ok(raster.to_escpos_bytes(options.align, options.max_band_height, options.cut))
}

/// Decodes and encodes `source` directly into a TSC `BITMAP` command.
pub fn encode_tsc_bitmap(
    source: ImageSource<'_>,
    x: u16,
    y: u16,
    width: u16,
    mode: TscBitmapMode,
) -> Result<Vec<u8>> {
    let opts = ImageOptions {
        width: Some(width),
        ..ImageOptions::default()
    };
    let raster = prepare_image(source, &opts)?;
    Ok(raster.to_tsc_bitmap_bytes(x, y, mode))
}
