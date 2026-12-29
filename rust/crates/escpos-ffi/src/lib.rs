//! Thin C ABI FFI layer over `escpos-core`.
//!
//! Exposed as a `cdylib` (`libescpos_ffi.so`) for Android and built as a
//! `staticlib` (`EscposFfi.xcframework`) for iOS, linked into the shared C++
//! Nitro `HybridObject` library. All exported functions catch Rust panics
//! before crossing the C ABI boundary.

mod json;
mod types;

use std::ffi::{CString, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};

use escpos_core::escpos::hardware::{CutMode, CutOptions, DrawerOptions, DrawerPin, StatusRequest};
use escpos_core::image::{ImageSource, RasterImage};
use escpos_core::{Error, PaperConfig, Result};

pub use types::{
    ERROR_PANIC, EscposRasterResult, EscposResult, FfiBarcodeOptions, FfiImageOptions,
    FfiQrOptions, FfiRowOptions, FfiTextOptions,
};

fn guarded(f: impl FnOnce() -> Result<Vec<u8>>) -> EscposResult {
    if let Ok(res) = catch_unwind(AssertUnwindSafe(f)) {
        EscposResult::from_result(res)
    } else {
        let (code, msg) = types::error_code_panic_msg();
        EscposResult::err(code, msg)
    }
}

/// # Safety
/// `ptr` must be valid for `len` bytes if `len > 0`.
unsafe fn read_bytes<'a>(ptr: *const u8, len: usize) -> Result<&'a [u8]> {
    if len == 0 {
        return Ok(&[]);
    }
    if ptr.is_null() {
        return Err(Error::invalid_argument(
            "null byte pointer with non-zero len",
        ));
    }
    // SAFETY: Caller guarantees `ptr` is valid for `len` bytes.
    Ok(unsafe { std::slice::from_raw_parts(ptr, len) })
}

/// # Safety
/// `ptr` must be valid for `len` UTF-8 bytes if `len > 0`.
unsafe fn read_utf8<'a>(ptr: *const u8, len: usize) -> Result<&'a str> {
    // SAFETY: Delegated to `read_bytes`.
    let bytes = unsafe { read_bytes(ptr, len)? };
    std::str::from_utf8(bytes)
        .map_err(|err| Error::invalid_argument(format!("invalid UTF-8 input: {err}")))
}

/// Returns a null-terminated UTF-8 string with the library version.
///
/// The returned pointer has `'static` lifetime and must not be freed by the caller.
#[unsafe(no_mangle)]
pub extern "C" fn escpos_version() -> *const c_char {
    escpos_core::VERSION_CSTR.as_ptr()
}

/// Frees a byte buffer previously returned in [`EscposResult`].
///
/// # Safety
/// `(ptr, len, cap)` must come from a single [`EscposResult`] and be freed at most once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn escpos_free_bytes(ptr: *mut u8, len: usize, cap: usize) {
    if !ptr.is_null() && cap > 0 {
        // SAFETY: Reconstructs the `Vec<u8>` leaked in `EscposResult::ok`.
        let _ = unsafe { Vec::from_raw_parts(ptr, len, cap) };
    }
}

/// Frees an error message previously returned in [`EscposResult`].
///
/// # Safety
/// `msg` must come from [`EscposResult::error_message`] and be freed at most once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn escpos_free_error(msg: *mut c_char) {
    if !msg.is_null() {
        // SAFETY: Reconstructs the `CString` leaked in `EscposResult::err`.
        let _ = unsafe { CString::from_raw(msg) };
    }
}

/// `ESC @` — Initialize printer.
#[unsafe(no_mangle)]
pub extern "C" fn escpos_init() -> EscposResult {
    guarded(|| Ok(escpos_core::escpos::init().to_vec()))
}

/// `ESC d n` — Feed `lines` lines.
#[unsafe(no_mangle)]
pub extern "C" fn escpos_feed_lines(lines: u8) -> EscposResult {
    guarded(|| Ok(escpos_core::escpos::feed_lines(lines).to_vec()))
}

/// `ESC J n` — Feed `dots` vertical motion units.
#[unsafe(no_mangle)]
pub extern "C" fn escpos_feed_dots(dots: u8) -> EscposResult {
    guarded(|| Ok(escpos_core::escpos::feed_dots(dots).to_vec()))
}

/// Feed + paper cut (`mode`: `0 = full`, `1 = partial`).
#[unsafe(no_mangle)]
pub extern "C" fn escpos_cut(mode: u8, feed_lines: u8) -> EscposResult {
    guarded(|| {
        let cut_mode = match mode {
            0 => CutMode::Full,
            1 => CutMode::Partial,
            v => return Err(Error::invalid_argument(format!("invalid cut mode: {v}"))),
        };
        Ok(escpos_core::escpos::cut(CutOptions {
            mode: cut_mode,
            feed_lines,
        }))
    })
}

/// Cash drawer pulse (`pin`: `0 = pin2`, `1 = pin5`).
#[unsafe(no_mangle)]
pub extern "C" fn escpos_drawer(pin: u8, on_ms: u16, off_ms: u16) -> EscposResult {
    guarded(|| {
        let drawer_pin = match pin {
            0 => DrawerPin::Pin2,
            1 => DrawerPin::Pin5,
            v => return Err(Error::invalid_argument(format!("invalid drawer pin: {v}"))),
        };
        Ok(escpos_core::escpos::drawer(DrawerOptions {
            pin: drawer_pin,
            on_ms,
            off_ms,
        })
        .to_vec())
    })
}

/// Buzzer beep (`count` and `duration_units` in `1..=9`).
#[unsafe(no_mangle)]
pub extern "C" fn escpos_beep(count: u8, duration_units: u8) -> EscposResult {
    guarded(|| Ok(escpos_core::escpos::beep(count, duration_units)?.to_vec()))
}

/// Print printer self-test page.
#[unsafe(no_mangle)]
pub extern "C" fn escpos_self_test() -> EscposResult {
    guarded(|| Ok(escpos_core::escpos::self_test().to_vec()))
}

/// Real-time status query (`request`: `1..=4`).
#[unsafe(no_mangle)]
pub extern "C" fn escpos_status(request: u8) -> EscposResult {
    guarded(|| {
        let req = match request {
            1 => StatusRequest::Printer,
            2 => StatusRequest::Offline,
            3 => StatusRequest::Error,
            4 => StatusRequest::PaperRoll,
            v => {
                return Err(Error::invalid_argument(format!(
                    "invalid status request: {v}"
                )));
            }
        };
        Ok(escpos_core::escpos::status(req).to_vec())
    })
}

/// Horizontal rule filling `chars_per_line`.
#[unsafe(no_mangle)]
pub extern "C" fn escpos_hr(ch: u32, dots_per_line: u16, chars_per_line: u16) -> EscposResult {
    guarded(|| {
        let character = char::from_u32(ch)
            .ok_or_else(|| Error::invalid_argument(format!("invalid unicode scalar: {ch}")))?;
        escpos_core::layout::hr(
            character,
            PaperConfig::Custom {
                dots_per_line,
                chars_per_line,
            },
        )
    })
}

/// Self-closing styled text command.
///
/// # Safety
/// `text_ptr` must be valid for `text_len` UTF-8 bytes; `opts` must be a valid non-null pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn escpos_text(
    text_ptr: *const u8,
    text_len: usize,
    opts: *const FfiTextOptions,
) -> EscposResult {
    guarded(|| {
        if opts.is_null() {
            return Err(Error::invalid_argument("null FfiTextOptions pointer"));
        }
        // SAFETY: Checked non-null; caller guarantees valid pointers.
        let content = unsafe { read_utf8(text_ptr, text_len)? };
        let core_opts = unsafe { *opts }.into_core()?;
        escpos_core::escpos::text(content, &core_opts)
    })
}

/// Two-column receipt row (`left` left-aligned, `right` right-aligned).
///
/// # Safety
/// String pointers must be valid for their lengths; `opts` must be non-null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn escpos_row(
    left_ptr: *const u8,
    left_len: usize,
    right_ptr: *const u8,
    right_len: usize,
    opts: *const FfiRowOptions,
) -> EscposResult {
    guarded(|| {
        if opts.is_null() {
            return Err(Error::invalid_argument("null FfiRowOptions pointer"));
        }
        // SAFETY: Checked non-null; caller guarantees valid pointers.
        let left = unsafe { read_utf8(left_ptr, left_len)? };
        let right = unsafe { read_utf8(right_ptr, right_len)? };
        let core_opts = unsafe { *opts }.into_core()?;
        escpos_core::layout::row(left, right, &core_opts)
    })
}

/// Multi-column table encoded from a UTF-8 JSON `TableSpec`.
///
/// # Safety
/// `json_ptr` must be valid for `json_len` UTF-8 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn escpos_table_json(json_ptr: *const u8, json_len: usize) -> EscposResult {
    guarded(|| {
        // SAFETY: Caller guarantees valid UTF-8 slice.
        let raw = unsafe { read_utf8(json_ptr, json_len)? };
        json::encode_table_from_json(raw)
    })
}

/// QR code command (native `GS ( k` or Rust raster `GS v 0`).
///
/// # Safety
/// `data_ptr` must be valid for `data_len` UTF-8 bytes; `opts` must be non-null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn escpos_qr(
    data_ptr: *const u8,
    data_len: usize,
    opts: *const FfiQrOptions,
) -> EscposResult {
    guarded(|| {
        if opts.is_null() {
            return Err(Error::invalid_argument("null FfiQrOptions pointer"));
        }
        // SAFETY: Checked non-null; caller guarantees valid pointers.
        let data = unsafe { read_utf8(data_ptr, data_len)? };
        let core_opts = unsafe { *opts }.into_core()?;
        escpos_core::escpos::qr(data, &core_opts)
    })
}

/// 1D barcode command (`GS k`).
///
/// # Safety
/// `data_ptr` must be valid for `data_len` UTF-8 bytes; `opts` must be non-null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn escpos_barcode(
    data_ptr: *const u8,
    data_len: usize,
    opts: *const FfiBarcodeOptions,
) -> EscposResult {
    guarded(|| {
        if opts.is_null() {
            return Err(Error::invalid_argument("null FfiBarcodeOptions pointer"));
        }
        // SAFETY: Checked non-null; caller guarantees valid pointers.
        let data = unsafe { read_utf8(data_ptr, data_len)? };
        let core_opts = unsafe { *opts }.into_core()?;
        escpos_core::escpos::barcode(data, &core_opts)
    })
}

/// Decodes and dithers an image into a reusable 1-bit packed raster buffer.
///
/// # Safety
/// `source_ptr` must be valid for `source_len` bytes; `opts` must be non-null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn escpos_prepare_image(
    source_ptr: *const u8,
    source_len: usize,
    is_base64: bool,
    opts: *const FfiImageOptions,
) -> EscposRasterResult {
    let res = catch_unwind(AssertUnwindSafe(|| -> Result<RasterImage> {
        if opts.is_null() {
            return Err(Error::invalid_argument("null FfiImageOptions pointer"));
        }
        // SAFETY: Checked non-null; caller guarantees valid pointers.
        let core_opts = unsafe { *opts }.into_core()?;
        if is_base64 {
            let b64 = unsafe { read_utf8(source_ptr, source_len)? };
            escpos_core::image::prepare_image(ImageSource::Base64(b64), &core_opts)
        } else {
            let bytes = unsafe { read_bytes(source_ptr, source_len)? };
            escpos_core::image::prepare_image(ImageSource::Bytes(bytes), &core_opts)
        }
    }));

    match res {
        Ok(Ok(raster)) => {
            let width_dots = raster.width_dots();
            let height_dots = raster.height_dots();
            let width_bytes = raster.width_bytes();
            EscposRasterResult {
                width_dots,
                height_dots,
                width_bytes,
                buffer: EscposResult::ok(raster.into_data()),
            }
        }
        Ok(Err(err)) => EscposRasterResult::err(err.code() as u32, err.message()),
        Err(_) => {
            let (code, msg) = types::error_code_panic_msg();
            EscposRasterResult::err(code, msg)
        }
    }
}

/// Decodes, dithers, and encodes an image directly to ESC/POS `GS v 0` bytes.
///
/// # Safety
/// `source_ptr` must be valid for `source_len` bytes; `opts` must be non-null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn escpos_encode_image(
    source_ptr: *const u8,
    source_len: usize,
    is_base64: bool,
    opts: *const FfiImageOptions,
) -> EscposResult {
    guarded(|| {
        if opts.is_null() {
            return Err(Error::invalid_argument("null FfiImageOptions pointer"));
        }
        // SAFETY: Checked non-null; caller guarantees valid pointers.
        let core_opts = unsafe { *opts }.into_core()?;
        if is_base64 {
            let b64 = unsafe { read_utf8(source_ptr, source_len)? };
            escpos_core::image::encode_escpos_image(ImageSource::Base64(b64), &core_opts)
        } else {
            let bytes = unsafe { read_bytes(source_ptr, source_len)? };
            escpos_core::image::encode_escpos_image(ImageSource::Bytes(bytes), &core_opts)
        }
    })
}

/// Encodes a previously prepared 1-bit raster buffer into ESC/POS `GS v 0` bytes.
///
/// # Safety
/// `data_ptr` must be valid for `data_len` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn escpos_encode_raster(
    data_ptr: *const u8,
    data_len: usize,
    width_dots: u16,
    height_dots: u16,
    width_bytes: u16,
    align: u8,
    max_band_height: u16,
    cut_mode: i8,
    cut_feed_lines: u8,
) -> EscposResult {
    guarded(|| {
        // SAFETY: Caller guarantees valid slice.
        let data = unsafe { read_bytes(data_ptr, data_len)? };
        let align_val = types::parse_align(align)?;
        let cut_opts = types::parse_cut_options(cut_mode, cut_feed_lines)?;
        escpos_core::image::encode_escpos_raster_slice(
            data,
            width_dots,
            height_dots,
            width_bytes,
            align_val,
            max_band_height,
            cut_opts,
        )
    })
}

/// Encodes a TSC label from a UTF-8 JSON `LabelSpec`.
///
/// # Safety
/// `json_ptr` must be valid for `json_len` UTF-8 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsc_encode_label_json(
    json_ptr: *const u8,
    json_len: usize,
) -> EscposResult {
    guarded(|| {
        // SAFETY: Caller guarantees valid UTF-8 slice.
        let raw = unsafe { read_utf8(json_ptr, json_len)? };
        json::encode_tsc_label_from_json(raw)
    })
}

#[cfg(test)]
mod tests {
    use std::ffi::CStr;

    use escpos_core::ErrorCode;

    use super::*;

    #[test]
    fn ffi_version_matches_core() {
        // SAFETY: `escpos_version` returns a static null-terminated UTF-8 string.
        let version = unsafe { CStr::from_ptr(escpos_version()) }
            .to_str()
            .expect("valid UTF-8");
        assert_eq!(version, escpos_core::version());
    }

    #[test]
    fn ffi_text_and_free_roundtrip() {
        let msg = "Hello";
        let opts = FfiTextOptions {
            align: 1,
            bold: true,
            underline: 0,
            invert: false,
            rotate: false,
            font: 0,
            size_width: 1,
            size_height: 1,
            encoding: 0,
            code_page_number: -1,
            wrap_width: 0,
            newline: true,
        };
        // SAFETY: Valid UTF-8 pointer and stack-allocated options struct.
        let res = unsafe { escpos_text(msg.as_ptr(), msg.len(), &raw const opts) };
        assert_eq!(res.error_code, 0);
        assert!(res.error_message.is_null());
        // SAFETY: Valid buffer returned by `escpos_text`.
        let slice = unsafe { std::slice::from_raw_parts(res.data, res.len) };
        assert!(slice.starts_with(&[0x1B, b'a', 1, 0x1B, b'E', 1]));
        // SAFETY: Freed once.
        unsafe { escpos_free_bytes(res.data, res.len, res.cap) };
    }

    #[test]
    fn ffi_table_and_tsc_json_roundtrip() {
        let table_json = r#"{"columns":[{"align":"left","header":"Item"},{"width":8,"align":"right","header":"Price"}],"rows":[["Coffee","25.000"]]}"#;
        // SAFETY: Valid UTF-8 JSON bytes.
        let res = unsafe { escpos_table_json(table_json.as_ptr(), table_json.len()) };
        assert_eq!(res.error_code, 0);
        assert!(res.len > 0);
        // SAFETY: Freed once.
        unsafe { escpos_free_bytes(res.data, res.len, res.cap) };

        let tsc_json = r#"{"paper":{"widthMm":40,"heightMm":30},"elements":[{"type":"text","text":"Hi","x":10,"y":10}]}"#;
        // SAFETY: Valid UTF-8 JSON bytes.
        let res = unsafe { tsc_encode_label_json(tsc_json.as_ptr(), tsc_json.len()) };
        assert_eq!(res.error_code, 0);
        assert!(res.len > 0);
        // SAFETY: Freed once.
        unsafe { escpos_free_bytes(res.data, res.len, res.cap) };
    }

    #[test]
    fn ffi_error_handling_sets_code_and_message() {
        let res = escpos_beep(0, 5);
        assert_eq!(res.error_code, ErrorCode::InvalidArgument as u32);
        assert!(res.data.is_null());
        assert!(!res.error_message.is_null());
        // SAFETY: Freed once.
        unsafe { escpos_free_error(res.error_message) };
    }
}
