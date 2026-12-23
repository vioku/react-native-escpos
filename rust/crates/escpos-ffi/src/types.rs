//! `#[repr(C)]` option structs and result types shared across the C ABI boundary.

use std::ffi::{CString, c_char};

use escpos_core::escpos::barcode::{BarcodeFormat, BarcodeOptions, HriPosition};
use escpos_core::escpos::command::{Align, Font, TextSize, Underline};
use escpos_core::escpos::hardware::{CutMode, CutOptions};
use escpos_core::escpos::qr::{QrLevel, QrMode, QrOptions};
use escpos_core::escpos::text::TextOptions;
use escpos_core::image::{AlphaBackground, DitherMode, ImageOptions};
use escpos_core::layout::RowOptions;
use escpos_core::{Encoding, Error, PaperConfig, Result};

/// Error code returned when a Rust panic is caught at the FFI boundary.
pub const ERROR_PANIC: u32 = 99;

/// Heap-allocated byte buffer or error returned across the C ABI.
///
/// On success (`error_code == 0`), the caller owns `(data, len, cap)` and must
/// release it via `escpos_free_bytes(data, len, cap)`.
/// On failure (`error_code != 0`), `error_message` is a null-terminated UTF-8
/// string that must be released via `escpos_free_error(error_message)`.
#[repr(C)]
#[derive(Debug)]
pub struct EscposResult {
    pub data: *mut u8,
    pub len: usize,
    pub cap: usize,
    pub error_code: u32,
    pub error_message: *mut c_char,
}

impl EscposResult {
    pub(crate) fn ok(mut bytes: Vec<u8>) -> Self {
        let data = bytes.as_mut_ptr();
        let len = bytes.len();
        let cap = bytes.capacity();
        std::mem::forget(bytes);
        Self {
            data,
            len,
            cap,
            error_code: 0,
            error_message: std::ptr::null_mut(),
        }
    }

    pub(crate) fn err(code: u32, message: &str) -> Self {
        let sanitized = message.replace('\0', " ");
        let c_msg = CString::new(sanitized).map_or(std::ptr::null_mut(), CString::into_raw);
        Self {
            data: std::ptr::null_mut(),
            len: 0,
            cap: 0,
            error_code: code,
            error_message: c_msg,
        }
    }

    pub(crate) fn from_result(res: Result<Vec<u8>>) -> Self {
        match res {
            Ok(bytes) => Self::ok(bytes),
            Err(err) => Self::err(err.code() as u32, err.message()),
        }
    }
}

/// Result returned by `escpos_prepare_image` containing bitmap metadata and packed pixels.
#[repr(C)]
#[derive(Debug)]
pub struct EscposRasterResult {
    pub width_dots: u16,
    pub height_dots: u16,
    pub width_bytes: u16,
    pub buffer: EscposResult,
}

impl EscposRasterResult {
    pub(crate) fn err(code: u32, message: &str) -> Self {
        Self {
            width_dots: 0,
            height_dots: 0,
            width_bytes: 0,
            buffer: EscposResult::err(code, message),
        }
    }
}

/// C ABI options for `escpos_text`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
#[allow(clippy::struct_excessive_bools)]
pub struct FfiTextOptions {
    /// `0 = left`, `1 = center`, `2 = right`.
    pub align: u8,
    pub bold: bool,
    /// `0 = none`, `1 = single`, `2 = double`.
    pub underline: u8,
    pub invert: bool,
    pub rotate: bool,
    /// `0 = A`, `1 = B`.
    pub font: u8,
    /// Width scale `1..=8`.
    pub size_width: u8,
    /// Height scale `1..=8`.
    pub size_height: u8,
    /// `0 = cp437`, `1 = cp850`, `2 = cp1252`, `3 = gbk`, `4 = shift_jis`, `5 = utf8`, `6 = auto`.
    pub encoding: u8,
    /// `-1` for default code page, or `0..=255` explicit `ESC t n`.
    pub code_page_number: i16,
    /// `0` disables wrapping; otherwise wrap column width.
    pub wrap_width: u16,
    pub newline: bool,
}

/// C ABI options for `escpos_row`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct FfiRowOptions {
    pub dots_per_line: u16,
    pub chars_per_line: u16,
    pub bold: bool,
    pub underline: u8,
    pub invert: bool,
    pub font: u8,
    pub encoding: u8,
    pub code_page_number: i16,
    pub gap: u8,
}

/// C ABI options for `escpos_qr`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct FfiQrOptions {
    /// Module size `1..=16`.
    pub size: u8,
    /// `0 = L`, `1 = M`, `2 = Q`, `3 = H`.
    pub level: u8,
    /// `0 = left`, `1 = center`, `2 = right`.
    pub align: u8,
    /// `0 = native`, `1 = raster`.
    pub mode: u8,
}

/// C ABI options for `escpos_barcode`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct FfiBarcodeOptions {
    /// `65..=73` (`BarcodeFormat` discriminant).
    pub format: u8,
    /// `2..=6`.
    pub width: u8,
    /// `1..=255`.
    pub height: u8,
    /// `0 = none`, `1 = above`, `2 = below`, `3 = both`.
    pub hri_position: u8,
    /// `0 = A`, `1 = B`.
    pub hri_font: u8,
    /// `0 = left`, `1 = center`, `2 = right`.
    pub align: u8,
}

/// C ABI options for `escpos_prepare_image` and `escpos_encode_image`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct FfiImageOptions {
    /// `0` means use `dots_per_line`.
    pub width: u16,
    pub dots_per_line: u16,
    pub chars_per_line: u16,
    /// `0 = left`, `1 = center`, `2 = right`.
    pub align: u8,
    /// `0 = threshold`, `1 = floyd-steinberg`, `2 = atkinson`.
    pub dither: u8,
    pub threshold: u8,
    /// `0` disables banding; default `256`.
    pub max_band_height: u16,
    /// `0 = white`, `1 = black`.
    pub background: u8,
    /// `-1` = no cut, `0` = full cut, `1` = partial cut.
    pub cut_mode: i8,
    pub cut_feed_lines: u8,
}

pub(crate) fn parse_align(v: u8) -> Result<Align> {
    match v {
        0 => Ok(Align::Left),
        1 => Ok(Align::Center),
        2 => Ok(Align::Right),
        _ => Err(Error::invalid_argument(format!("invalid align: {v}"))),
    }
}

pub(crate) fn parse_font(v: u8) -> Result<Font> {
    match v {
        0 => Ok(Font::A),
        1 => Ok(Font::B),
        _ => Err(Error::invalid_argument(format!("invalid font: {v}"))),
    }
}

pub(crate) fn parse_underline(v: u8) -> Result<Underline> {
    match v {
        0 => Ok(Underline::None),
        1 => Ok(Underline::Single),
        2 => Ok(Underline::Double),
        _ => Err(Error::invalid_argument(format!("invalid underline: {v}"))),
    }
}

pub(crate) fn parse_encoding(v: u8) -> Result<Encoding> {
    match v {
        0 => Ok(Encoding::Cp437),
        1 => Ok(Encoding::Cp850),
        2 => Ok(Encoding::Cp1252),
        3 => Ok(Encoding::Gbk),
        4 => Ok(Encoding::ShiftJis),
        5 => Ok(Encoding::Utf8),
        6 => Ok(Encoding::Auto),
        _ => Err(Error::unsupported_encoding(format!(
            "invalid encoding code: {v}"
        ))),
    }
}

pub(crate) fn parse_code_page(v: i16) -> Result<Option<u8>> {
    if v < 0 {
        Ok(None)
    } else if let Ok(byte) = u8::try_from(v) {
        Ok(Some(byte))
    } else {
        Err(Error::invalid_argument(format!(
            "code_page_number out of range 0..=255: {v}"
        )))
    }
}

pub(crate) fn parse_cut_options(cut_mode: i8, feed_lines: u8) -> Result<Option<CutOptions>> {
    match cut_mode {
        -1 => Ok(None),
        0 => Ok(Some(CutOptions {
            mode: CutMode::Full,
            feed_lines,
        })),
        1 => Ok(Some(CutOptions {
            mode: CutMode::Partial,
            feed_lines,
        })),
        _ => Err(Error::invalid_argument(format!(
            "invalid cut_mode: {cut_mode}"
        ))),
    }
}

impl FfiTextOptions {
    pub(crate) fn into_core(self) -> Result<TextOptions> {
        Ok(TextOptions {
            align: parse_align(self.align)?,
            bold: self.bold,
            underline: parse_underline(self.underline)?,
            invert: self.invert,
            rotate: self.rotate,
            font: parse_font(self.font)?,
            size: TextSize::new(self.size_width, self.size_height)?,
            encoding: parse_encoding(self.encoding)?,
            code_page_number: parse_code_page(self.code_page_number)?,
            wrap_width: if self.wrap_width == 0 {
                None
            } else {
                Some(usize::from(self.wrap_width))
            },
            newline: self.newline,
        })
    }
}

impl FfiRowOptions {
    pub(crate) fn into_core(self) -> Result<RowOptions> {
        Ok(RowOptions {
            paper: PaperConfig::Custom {
                dots_per_line: self.dots_per_line,
                chars_per_line: self.chars_per_line,
            },
            bold: self.bold,
            underline: parse_underline(self.underline)?,
            invert: self.invert,
            font: parse_font(self.font)?,
            encoding: parse_encoding(self.encoding)?,
            code_page_number: parse_code_page(self.code_page_number)?,
            gap: usize::from(self.gap),
        })
    }
}

impl FfiQrOptions {
    pub(crate) fn into_core(self) -> Result<QrOptions> {
        let level = match self.level {
            0 => QrLevel::L,
            1 => QrLevel::M,
            2 => QrLevel::Q,
            3 => QrLevel::H,
            v => return Err(Error::invalid_argument(format!("invalid QR level: {v}"))),
        };
        let mode = match self.mode {
            0 => QrMode::Native,
            1 => QrMode::Raster,
            v => return Err(Error::invalid_argument(format!("invalid QR mode: {v}"))),
        };
        Ok(QrOptions {
            size: self.size,
            level,
            align: parse_align(self.align)?,
            mode,
        })
    }
}

impl FfiBarcodeOptions {
    pub(crate) fn into_core(self) -> Result<BarcodeOptions> {
        let format = match self.format {
            65 => BarcodeFormat::UpcA,
            66 => BarcodeFormat::UpcE,
            67 => BarcodeFormat::Ean13,
            68 => BarcodeFormat::Ean8,
            69 => BarcodeFormat::Code39,
            70 => BarcodeFormat::Itf,
            71 => BarcodeFormat::Codabar,
            72 => BarcodeFormat::Code93,
            73 => BarcodeFormat::Code128,
            v => {
                return Err(Error::invalid_argument(format!(
                    "invalid barcode format: {v}"
                )));
            }
        };
        let hri_position = match self.hri_position {
            0 => HriPosition::None,
            1 => HriPosition::Above,
            2 => HriPosition::Below,
            3 => HriPosition::Both,
            v => {
                return Err(Error::invalid_argument(format!(
                    "invalid HRI position: {v}"
                )));
            }
        };
        Ok(BarcodeOptions {
            format,
            width: self.width,
            height: self.height,
            hri_position,
            hri_font: parse_font(self.hri_font)?,
            align: parse_align(self.align)?,
        })
    }
}

impl FfiImageOptions {
    pub(crate) fn into_core(self) -> Result<ImageOptions> {
        let dither = match self.dither {
            0 => DitherMode::Threshold,
            1 => DitherMode::FloydSteinberg,
            2 => DitherMode::Atkinson,
            v => return Err(Error::invalid_argument(format!("invalid dither mode: {v}"))),
        };
        let background = match self.background {
            0 => AlphaBackground::White,
            1 => AlphaBackground::Black,
            v => {
                return Err(Error::invalid_argument(format!(
                    "invalid alpha background: {v}"
                )));
            }
        };
        Ok(ImageOptions {
            width: if self.width == 0 {
                None
            } else {
                Some(self.width)
            },
            align: parse_align(self.align)?,
            dither,
            threshold: self.threshold,
            paper: PaperConfig::Custom {
                dots_per_line: self.dots_per_line,
                chars_per_line: self.chars_per_line,
            },
            max_band_height: self.max_band_height,
            background,
            cut: parse_cut_options(self.cut_mode, self.cut_feed_lines)?,
        })
    }
}

pub(crate) fn error_code_panic_msg() -> (u32, &'static str) {
    (ERROR_PANIC, "internal Rust panic caught at FFI boundary")
}
