//! ESC/POS 1D barcode command builder (`GS k`).

use crate::error::{Error, Result};
use crate::escpos::command::{self, Align, Font, GS};

/// Supported 1D barcode symbologies (`GS k m n d1..dn`, `m = 65..=73`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
#[repr(u8)]
pub enum BarcodeFormat {
    /// UPC-A (11–12 numeric digits).
    UpcA = 65,
    /// UPC-E (6–8 or 11–12 numeric digits).
    UpcE = 66,
    /// EAN-13 / JAN-13 (12–13 numeric digits).
    Ean13 = 67,
    /// EAN-8 / JAN-8 (7–8 numeric digits).
    Ean8 = 68,
    /// CODE 39.
    Code39 = 69,
    /// Interleaved 2 of 5 (even number of digits).
    Itf = 70,
    /// CODABAR (NW-7).
    Codabar = 71,
    /// CODE 93.
    Code93 = 72,
    /// CODE 128 (default).
    #[default]
    Code128 = 73,
}

/// Human-Readable Interpretation (HRI) text position (`GS H n`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
#[repr(u8)]
pub enum HriPosition {
    /// Do not print HRI characters (`0`).
    None = 0,
    /// Print HRI above the barcode (`1`).
    Above = 1,
    /// Print HRI below the barcode (`2`, default).
    #[default]
    Below = 2,
    /// Print HRI both above and below (`3`).
    Both = 3,
}

/// Options for [`barcode`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BarcodeOptions {
    /// Barcode symbology (default: [`BarcodeFormat::Code128`]).
    pub format: BarcodeFormat,
    /// Bar module width (`2..=6`, default: `2`).
    pub width: u8,
    /// Barcode height in dots (`1..=255`, default: `64`).
    pub height: u8,
    /// HRI text placement (default: [`HriPosition::Below`]).
    pub hri_position: HriPosition,
    /// HRI character font (default: [`Font::A`]).
    pub hri_font: Font,
    /// Horizontal alignment (default: [`Align::Center`]).
    pub align: Align,
}

impl Default for BarcodeOptions {
    fn default() -> Self {
        Self {
            format: BarcodeFormat::Code128,
            width: 2,
            height: 64,
            hri_position: HriPosition::Below,
            hri_font: Font::A,
            align: Align::Center,
        }
    }
}

/// Builds a self-closing ESC/POS byte sequence for a 1D barcode.
///
/// For [`BarcodeFormat::Code128`], if `data` does not already begin with an
/// explicit code set prefix (`{A`, `{B`, or `{C`), `{B` is automatically
/// prepended so alphanumeric strings print reliably on standard printers.
pub fn barcode(data: &str, options: &BarcodeOptions) -> Result<Vec<u8>> {
    if data.is_empty() {
        return Err(Error::invalid_argument("barcode data must not be empty"));
    }
    if !(2..=6).contains(&options.width) {
        return Err(Error::invalid_argument(format!(
            "barcode width must be in 2..=6, got {}",
            options.width
        )));
    }
    if options.height == 0 {
        return Err(Error::invalid_argument(
            "barcode height must be in 1..=255, got 0",
        ));
    }

    let payload = prepare_payload(data, options.format)?;
    let len = u8::try_from(payload.len())
        .map_err(|_| Error::invalid_argument("barcode payload exceeds 255 bytes"))?;

    let mut out = Vec::with_capacity(payload.len() + 24);
    if options.align != Align::Left {
        out.extend_from_slice(&command::align(options.align));
    }

    // GS w n — bar width
    out.extend_from_slice(&[GS, b'w', options.width]);
    // GS h n — bar height
    out.extend_from_slice(&[GS, b'h', options.height]);
    // GS f n — HRI font
    out.extend_from_slice(&[GS, b'f', options.hri_font as u8]);
    // GS H n — HRI position
    out.extend_from_slice(&[GS, b'H', options.hri_position as u8]);
    // GS k m n d1..dn — print barcode
    out.extend_from_slice(&[GS, b'k', options.format as u8, len]);
    out.extend_from_slice(&payload);

    if options.align != Align::Left {
        out.extend_from_slice(&command::align(Align::Left));
    }

    Ok(out)
}

fn prepare_payload(data: &str, format: BarcodeFormat) -> Result<Vec<u8>> {
    if !data.is_ascii() {
        return Err(Error::invalid_argument(
            "barcode data must contain only ASCII characters",
        ));
    }

    match format {
        BarcodeFormat::Code128 => {
            if data.starts_with("{A") || data.starts_with("{B") || data.starts_with("{C") {
                Ok(data.as_bytes().to_vec())
            } else {
                let mut buf = Vec::with_capacity(data.len() + 2);
                buf.extend_from_slice(b"{B");
                buf.extend_from_slice(data.as_bytes());
                Ok(buf)
            }
        }
        BarcodeFormat::Itf => {
            if !data.bytes().all(|b| b.is_ascii_digit()) || !data.len().is_multiple_of(2) {
                return Err(Error::invalid_argument(
                    "ITF barcode requires an even number of ASCII digits",
                ));
            }
            Ok(data.as_bytes().to_vec())
        }
        _ => Ok(data.as_bytes().to_vec()),
    }
}
