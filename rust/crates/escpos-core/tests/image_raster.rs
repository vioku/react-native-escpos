//! Integration tests for image decoding, alpha compositing, dithering, and ESC/POS / TSC raster.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use escpos_core::ErrorCode;
use escpos_core::escpos::command::Align;
use escpos_core::escpos::hardware::{CutMode, CutOptions};
use escpos_core::image::{
    AlphaBackground, DitherMode, ImageOptions, ImageSource, TscBitmapMode, encode_escpos_image,
    encode_tsc_bitmap, prepare_image,
};

fn make_rgba_png(width: u32, height: u32, rgba: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    {
        let mut encoder = png::Encoder::new(&mut out, width, height);
        encoder.set_color(png::ColorType::Rgba);
        encoder.set_depth(png::BitDepth::Eight);
        let mut writer = encoder.write_header().unwrap();
        writer.write_image_data(rgba).unwrap();
    }
    out
}

#[test]
fn transparent_png_composites_onto_white_by_default_and_black_when_configured() {
    // 8x2 fully transparent PNG (RGBA = 0,0,0,0)
    let rgba = vec![0u8; 8 * 2 * 4];
    let png_bytes = make_rgba_png(8, 2, &rgba);

    let white_bg = prepare_image(
        ImageSource::Bytes(&png_bytes),
        &ImageOptions {
            width: Some(8),
            dither: DitherMode::Threshold,
            background: AlphaBackground::White,
            ..ImageOptions::default()
        },
    )
    .unwrap();
    assert_eq!(white_bg.width_dots(), 8);
    assert_eq!(white_bg.height_dots(), 2);
    assert_eq!(white_bg.width_bytes(), 1);
    assert_eq!(white_bg.data(), &[0x00, 0x00]); // all white dots

    let black_bg = prepare_image(
        ImageSource::Bytes(&png_bytes),
        &ImageOptions {
            width: Some(8),
            dither: DitherMode::Threshold,
            background: AlphaBackground::Black,
            ..ImageOptions::default()
        },
    )
    .unwrap();
    assert_eq!(black_bg.data(), &[0xFF, 0xFF]); // all black dots
}

#[test]
fn base64_data_uri_with_whitespace_decodes_cleanly() {
    // 8x1 solid black PNG
    let mut rgba = Vec::with_capacity(8 * 4);
    for _ in 0..8 {
        rgba.extend_from_slice(&[0, 0, 0, 255]);
    }
    let png_bytes = make_rgba_png(8, 1, &rgba);
    let b64 = STANDARD.encode(&png_bytes);
    let data_uri = format!("  data:image/png;base64,\n{b64}\r\n");

    let raster = prepare_image(
        ImageSource::Base64(&data_uri),
        &ImageOptions {
            width: Some(8),
            dither: DitherMode::Threshold,
            ..ImageOptions::default()
        },
    )
    .unwrap();
    assert_eq!(raster.data(), &[0xFF]);
}

#[test]
fn all_dither_modes_produce_valid_packed_rasters() {
    // 16x8 horizontal grayscale gradient
    let mut rgba = Vec::with_capacity(16 * 8 * 4);
    for _y in 0..8 {
        for x in 0..16u8 {
            let v = x * 17; // 0..=255
            rgba.extend_from_slice(&[v, v, v, 255]);
        }
    }
    let png_bytes = make_rgba_png(16, 8, &rgba);

    for mode in [
        DitherMode::Threshold,
        DitherMode::FloydSteinberg,
        DitherMode::Atkinson,
    ] {
        let raster = prepare_image(
            ImageSource::Bytes(&png_bytes),
            &ImageOptions {
                width: Some(16),
                dither: mode,
                ..ImageOptions::default()
            },
        )
        .unwrap();

        assert_eq!(raster.width_bytes(), 2);
        assert_eq!(raster.height_dots(), 8);
        assert_eq!(raster.data().len(), 16);
        // Gradient must have both black and white pixels.
        assert!(raster.data().iter().any(|&b| b != 0x00));
        assert!(raster.data().iter().any(|&b| b != 0xFF));
    }
}

#[test]
fn escpos_raster_supports_banding_align_and_cut() {
    // 8x10 solid black PNG -> with max_band_height = 4, expects 3 bands (4, 4, 2)
    let mut rgba = Vec::with_capacity(8 * 10 * 4);
    for _ in 0..80 {
        rgba.extend_from_slice(&[0, 0, 0, 255]);
    }
    let png_bytes = make_rgba_png(8, 10, &rgba);

    let bytes = encode_escpos_image(
        ImageSource::Bytes(&png_bytes),
        &ImageOptions {
            width: Some(8),
            align: Align::Center,
            dither: DitherMode::Threshold,
            max_band_height: 4,
            cut: Some(CutOptions {
                mode: CutMode::Partial,
                feed_lines: 2,
            }),
            ..ImageOptions::default()
        },
    )
    .unwrap();

    let mut expected = Vec::new();
    expected.extend_from_slice(&[0x1B, b'a', 1]); // Center
    // Band 1: 4 rows
    expected.extend_from_slice(&[0x1D, b'v', b'0', 0, 1, 0, 4, 0, 0xFF, 0xFF, 0xFF, 0xFF]);
    // Band 2: 4 rows
    expected.extend_from_slice(&[0x1D, b'v', b'0', 0, 1, 0, 4, 0, 0xFF, 0xFF, 0xFF, 0xFF]);
    // Band 3: 2 rows
    expected.extend_from_slice(&[0x1D, b'v', b'0', 0, 1, 0, 2, 0, 0xFF, 0xFF]);
    expected.extend_from_slice(&[0x1B, b'a', 0]); // Reset align
    expected.extend_from_slice(&[0x1B, b'd', 2, 0x1D, b'V', 1]); // Feed 2 + partial cut

    assert_eq!(bytes, expected);
}

#[test]
fn tsc_bitmap_inverts_bit_polarity_and_formats_header() {
    // 8x2: row 0 = all black, row 1 = all white
    let mut rgba = Vec::with_capacity(8 * 2 * 4);
    for _ in 0..8 {
        rgba.extend_from_slice(&[0, 0, 0, 255]);
    }
    for _ in 0..8 {
        rgba.extend_from_slice(&[255, 255, 255, 255]);
    }
    let png_bytes = make_rgba_png(8, 2, &rgba);

    let bytes = encode_tsc_bitmap(
        ImageSource::Bytes(&png_bytes),
        10,
        20,
        8,
        TscBitmapMode::Overwrite,
    )
    .unwrap();

    let mut expected = Vec::new();
    expected.extend_from_slice(b"BITMAP 10,20,1,2,0,");
    expected.extend_from_slice(&[0x00, 0xFF]); // TSC: 0 = black, 1 = white
    expected.extend_from_slice(b"\r\n");

    assert_eq!(bytes, expected);
}

#[test]
fn invalid_image_inputs_return_invalid_image_error() {
    let err = prepare_image(
        ImageSource::Bytes(b"not an image"),
        &ImageOptions::default(),
    )
    .unwrap_err();
    assert_eq!(err.code(), ErrorCode::InvalidImage);

    let err_b64 = prepare_image(
        ImageSource::Base64("!!!invalid!!!"),
        &ImageOptions::default(),
    )
    .unwrap_err();
    assert_eq!(err_b64.code(), ErrorCode::InvalidImage);
}
