//! Alpha compositing, grayscale conversion, bilinear resizing, and 1-bit dithering.

use crate::error::{Error, Result};
use crate::image::decode::RgbaImage;
use crate::image::{AlphaBackground, DitherMode, RasterImage};

/// Converts an [`RgbaImage`] into a 1-bit packed [`RasterImage`] of `target_width` dots.
pub(crate) fn process_to_raster(
    rgba: &RgbaImage,
    target_width: u16,
    dither: DitherMode,
    threshold: u8,
    background: AlphaBackground,
) -> Result<RasterImage> {
    if target_width == 0 {
        return Err(Error::invalid_argument(
            "image target width must be greater than 0",
        ));
    }

    let gray = rgba_to_grayscale(rgba, background);

    let src_w = usize::try_from(rgba.width)
        .map_err(|_| Error::invalid_image("image width exceeds addressable range"))?;
    let src_h = usize::try_from(rgba.height)
        .map_err(|_| Error::invalid_image("image height exceeds addressable range"))?;
    let dst_w = usize::from(target_width);
    let dst_h = ((src_h.saturating_mul(dst_w)) / src_w).max(1);

    let height_dots = u16::try_from(dst_h)
        .map_err(|_| Error::invalid_image("resized image height exceeds 65535 dots"))?;

    let resized = if src_w == dst_w && src_h == dst_h {
        gray
    } else {
        resize_bilinear(&gray, src_w, src_h, dst_w, dst_h)
    };

    let mono = match dither {
        DitherMode::Threshold => dither_threshold(&resized, threshold),
        DitherMode::FloydSteinberg => dither_floyd_steinberg(&resized, dst_w, dst_h, threshold),
        DitherMode::Atkinson => dither_atkinson(&resized, dst_w, dst_h, threshold),
    };

    let width_bytes = dst_w.div_ceil(8);
    let width_bytes_u16 = u16::try_from(width_bytes)
        .map_err(|_| Error::invalid_image("raster width_bytes exceeds u16"))?;

    let mut packed = vec![0u8; width_bytes * dst_h];
    for y in 0..dst_h {
        let row_src = y * dst_w;
        let row_dst = y * width_bytes;
        for x in 0..dst_w {
            if mono[row_src + x] {
                packed[row_dst + (x / 8)] |= 0x80 >> (x % 8);
            }
        }
    }

    Ok(RasterImage {
        width_dots: target_width,
        height_dots,
        width_bytes: width_bytes_u16,
        data: packed,
    })
}

fn rgba_to_grayscale(rgba: &RgbaImage, background: AlphaBackground) -> Vec<u8> {
    let bg = match background {
        AlphaBackground::White => 255u32,
        AlphaBackground::Black => 0u32,
    };

    let mut gray = Vec::with_capacity(rgba.data.len() / 4);
    for px in rgba.data.as_chunks::<4>().0 {
        let a = u32::from(px[3]);
        let inv_a = 255 - a;

        let r = (u32::from(px[0]) * a + bg * inv_a + 127) / 255;
        let g = (u32::from(px[1]) * a + bg * inv_a + 127) / 255;
        let b = (u32::from(px[2]) * a + bg * inv_a + 127) / 255;

        // ITU-R BT.601 luminance
        #[allow(clippy::cast_possible_truncation)]
        let luma = ((77 * r + 150 * g + 29 * b + 128) >> 8) as u8;
        gray.push(luma);
    }
    gray
}

#[allow(
    clippy::cast_precision_loss,
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss
)]
fn resize_bilinear(src: &[u8], src_w: usize, src_h: usize, dst_w: usize, dst_h: usize) -> Vec<u8> {
    let mut dst = vec![0u8; dst_w * dst_h];

    let x_scale = if dst_w > 1 {
        (src_w.saturating_sub(1)) as f32 / (dst_w - 1) as f32
    } else {
        0.0
    };
    let y_scale = if dst_h > 1 {
        (src_h.saturating_sub(1)) as f32 / (dst_h - 1) as f32
    } else {
        0.0
    };

    for y in 0..dst_h {
        let sy = (y as f32) * y_scale;
        let y0 = (sy.floor() as usize).min(src_h - 1);
        let y1 = (y0 + 1).min(src_h - 1);
        let fy = sy - (y0 as f32);

        for x in 0..dst_w {
            let sx = (x as f32) * x_scale;
            let x0 = (sx.floor() as usize).min(src_w - 1);
            let x1 = (x0 + 1).min(src_w - 1);
            let fx = sx - (x0 as f32);

            let p00 = f32::from(src[y0 * src_w + x0]);
            let p10 = f32::from(src[y0 * src_w + x1]);
            let p01 = f32::from(src[y1 * src_w + x0]);
            let p11 = f32::from(src[y1 * src_w + x1]);

            let top = p00 + (p10 - p00) * fx;
            let bottom = p01 + (p11 - p01) * fx;
            let value = (top + (bottom - top) * fy).round().clamp(0.0, 255.0);
            dst[y * dst_w + x] = value as u8;
        }
    }

    dst
}

fn dither_threshold(gray: &[u8], threshold: u8) -> Vec<bool> {
    gray.iter().map(|&v| v < threshold).collect()
}

fn dither_floyd_steinberg(gray: &[u8], width: usize, height: usize, threshold: u8) -> Vec<bool> {
    let mut buf: Vec<i16> = gray.iter().map(|&v| i16::from(v)).collect();
    let mut out = vec![false; buf.len()];
    let thresh = i16::from(threshold);

    for y in 0..height {
        for x in 0..width {
            let idx = y * width + x;
            let old = buf[idx].clamp(0, 255);
            let is_black = old < thresh;
            out[idx] = is_black;

            let new_val = if is_black { 0 } else { 255 };
            let err = old - new_val;

            if x + 1 < width {
                buf[idx + 1] += (err * 7) / 16;
            }
            if y + 1 < height {
                let next_row = (y + 1) * width;
                if x > 0 {
                    buf[next_row + x - 1] += (err * 3) / 16;
                }
                buf[next_row + x] += (err * 5) / 16;
                if x + 1 < width {
                    buf[next_row + x + 1] += err / 16;
                }
            }
        }
    }

    out
}

fn dither_atkinson(gray: &[u8], width: usize, height: usize, threshold: u8) -> Vec<bool> {
    let mut buf: Vec<i16> = gray.iter().map(|&v| i16::from(v)).collect();
    let mut out = vec![false; buf.len()];
    let thresh = i16::from(threshold);

    for y in 0..height {
        for x in 0..width {
            let idx = y * width + x;
            let old = buf[idx].clamp(0, 255);
            let is_black = old < thresh;
            out[idx] = is_black;

            let new_val = if is_black { 0 } else { 255 };
            let share = (old - new_val) / 8;

            if x + 1 < width {
                buf[idx + 1] += share;
            }
            if x + 2 < width {
                buf[idx + 2] += share;
            }
            if y + 1 < height {
                let row1 = (y + 1) * width;
                if x > 0 {
                    buf[row1 + x - 1] += share;
                }
                buf[row1 + x] += share;
                if x + 1 < width {
                    buf[row1 + x + 1] += share;
                }
            }
            if y + 2 < height {
                let row2 = (y + 2) * width;
                buf[row2 + x] += share;
            }
        }
    }

    out
}
