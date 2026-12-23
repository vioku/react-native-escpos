//! ESC/POS (`GS v 0` with banding) and TSC (`BITMAP`) raster emitters.

use crate::escpos::command::{self, Align, GS};
use crate::escpos::hardware::{CutOptions, cut};
use crate::image::{RasterImage, TscBitmapMode};

/// Default maximum height in dots per `GS v 0` raster band to protect printer RAM.
pub const DEFAULT_MAX_BAND_HEIGHT: u16 = 256;

/// Emits ESC/POS `GS v 0` raster commands for `raster`, chunked vertically into
/// bands of at most `max_band_height` dots (`0` disables banding).
///
/// Self-closing on `align` and optionally appends a paper cut command.
#[must_use]
pub(crate) fn encode_escpos_raster(
    raster: &RasterImage,
    align: Align,
    max_band_height: u16,
    cut_options: Option<CutOptions>,
) -> Vec<u8> {
    encode_escpos_raster_raw(
        &raster.data,
        raster.height_dots,
        raster.width_bytes,
        align,
        max_band_height,
        cut_options,
    )
}

#[must_use]
pub(crate) fn encode_escpos_raster_raw(
    data: &[u8],
    height_dots: u16,
    width_bytes_u16: u16,
    align: Align,
    max_band_height: u16,
    cut_options: Option<CutOptions>,
) -> Vec<u8> {
    let band_limit = if max_band_height == 0 {
        height_dots.max(1)
    } else {
        max_band_height
    };

    let width_bytes = usize::from(width_bytes_u16);
    let total_height = usize::from(height_dots);
    let band_step = usize::from(band_limit);
    let band_count = total_height.div_ceil(band_step);

    let mut out = Vec::with_capacity(data.len() + band_count * 8 + 16);

    if align != Align::Left {
        out.extend_from_slice(&command::align(align));
    }

    let [xl, xh] = width_bytes_u16.to_le_bytes();
    let mut y = 0usize;
    while y < total_height {
        let band_h = (total_height - y).min(band_step);
        #[allow(clippy::cast_possible_truncation)]
        let [yl, yh] = (band_h as u16).to_le_bytes();

        // GS v 0 m xL xH yL yH d1..dk (m = 0: normal density)
        out.extend_from_slice(&[GS, b'v', b'0', 0x00, xl, xh, yl, yh]);
        let byte_start = y * width_bytes;
        let byte_end = (y + band_h) * width_bytes;
        out.extend_from_slice(&data[byte_start..byte_end]);

        y += band_h;
    }

    if align != Align::Left {
        out.extend_from_slice(&command::align(Align::Left));
    }

    if let Some(opts) = cut_options {
        out.extend_from_slice(&cut(opts));
    }

    out
}

/// Emits a TSPL/TSC `BITMAP x,y,width_bytes,height,mode,<data>\r\n` command.
///
/// TSC uses inverted polarity compared to ESC/POS (`0` = black dot, `1` = white dot),
/// so every packed byte from `raster.data` is bitwise inverted.
#[must_use]
pub(crate) fn encode_tsc_bitmap(
    raster: &RasterImage,
    x: u16,
    y: u16,
    mode: TscBitmapMode,
) -> Vec<u8> {
    let header = format!(
        "BITMAP {x},{y},{},{},{},",
        raster.width_bytes, raster.height_dots, mode as u8
    );

    let mut out = Vec::with_capacity(header.len() + raster.data.len() + 2);
    out.extend_from_slice(header.as_bytes());
    out.extend(raster.data.iter().map(|&b| !b));
    out.extend_from_slice(b"\r\n");
    out
}
