//! ESC/POS QR code encoder supporting both native `GS ( k` and raster `GS v 0` fallback.

use qrcodegen::{QrCode, QrCodeEcc};

use crate::error::{Error, Result};
use crate::escpos::command::{self, Align, GS};

/// QR code error correction level.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum QrLevel {
    /// ~7% recovery capacity.
    L,
    /// ~15% recovery capacity (default).
    #[default]
    M,
    /// ~25% recovery capacity.
    Q,
    /// ~30% recovery capacity.
    H,
}

impl QrLevel {
    const fn to_native_byte(self) -> u8 {
        match self {
            Self::L => 48,
            Self::M => 49,
            Self::Q => 50,
            Self::H => 51,
        }
    }

    const fn to_ecc(self) -> QrCodeEcc {
        match self {
            Self::L => QrCodeEcc::Low,
            Self::M => QrCodeEcc::Medium,
            Self::Q => QrCodeEcc::Quartile,
            Self::H => QrCodeEcc::High,
        }
    }
}

/// QR code rendering strategy.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum QrMode {
    /// Printer-native ESC/POS `GS ( k` Model 2 command (compact, fast).
    #[default]
    Native,
    /// Render QR code into a monochrome raster bitmap (`GS v 0`) inside Rust.
    ///
    /// Use this for budget thermal printers that do not support `GS ( k`.
    Raster,
}

/// Options for [`qr`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct QrOptions {
    /// Module size in dots (`1..=16`, default: `6`).
    pub size: u8,
    /// Error correction level (default: [`QrLevel::M`]).
    pub level: QrLevel,
    /// Horizontal alignment (default: [`Align::Center`]).
    pub align: Align,
    /// Native command or Rust raster fallback (default: [`QrMode::Native`]).
    pub mode: QrMode,
}

impl Default for QrOptions {
    fn default() -> Self {
        Self {
            size: 6,
            level: QrLevel::M,
            align: Align::Center,
            mode: QrMode::Native,
        }
    }
}

/// Builds a self-closing ESC/POS byte sequence for a QR code.
pub fn qr(data: &str, options: &QrOptions) -> Result<Vec<u8>> {
    if data.is_empty() {
        return Err(Error::invalid_argument("QR data must not be empty"));
    }
    if !(1..=16).contains(&options.size) {
        return Err(Error::invalid_argument(format!(
            "QR module size must be in 1..=16, got {}",
            options.size
        )));
    }

    let mut out = Vec::new();
    if options.align != Align::Left {
        out.extend_from_slice(&command::align(options.align));
    }

    match options.mode {
        QrMode::Native => encode_native_qr(data.as_bytes(), options, &mut out)?,
        QrMode::Raster => encode_raster_qr(data, options, &mut out)?,
    }

    if options.align != Align::Left {
        out.extend_from_slice(&command::align(Align::Left));
    }

    Ok(out)
}

fn encode_native_qr(bytes: &[u8], options: &QrOptions, out: &mut Vec<u8>) -> Result<()> {
    let store_len = bytes
        .len()
        .checked_add(3)
        .and_then(|n| u16::try_from(n).ok())
        .ok_or_else(|| Error::encoding_failed("QR data exceeds ESC/POS maximum payload length"))?;
    let [pl, ph] = store_len.to_le_bytes();

    // Select QR Model 2 (cn=49, fn=65, n1=50, n2=0)
    out.extend_from_slice(&[GS, b'(', b'k', 4, 0, 49, 65, 50, 0]);
    // Set module size (cn=49, fn=67, n=size)
    out.extend_from_slice(&[GS, b'(', b'k', 3, 0, 49, 67, options.size]);
    // Set error correction level (cn=49, fn=69, n=48..51)
    out.extend_from_slice(&[GS, b'(', b'k', 3, 0, 49, 69, options.level.to_native_byte()]);
    // Store symbol data (cn=49, fn=80, m=48, d1..dk)
    out.extend_from_slice(&[GS, b'(', b'k', pl, ph, 49, 80, 48]);
    out.extend_from_slice(bytes);
    // Print symbol (cn=49, fn=81, m=48)
    out.extend_from_slice(&[GS, b'(', b'k', 3, 0, 49, 81, 48]);

    Ok(())
}

fn encode_raster_qr(data: &str, options: &QrOptions, out: &mut Vec<u8>) -> Result<()> {
    const QUIET_ZONE: i32 = 2;

    let code = QrCode::encode_text(data, options.level.to_ecc())
        .map_err(|err| Error::encoding_failed(format!("failed to encode QR code: {err}")))?;

    let scale = usize::from(options.size);
    let qr_modules = usize::try_from(code.size())
        .map_err(|_| Error::encoding_failed("invalid QR module size"))?;
    let total_modules = qr_modules + usize::try_from(QUIET_ZONE * 2).unwrap_or(4);
    let pixel_dim = total_modules * scale;

    let width_bytes = pixel_dim.div_ceil(8);
    let x_bytes = u16::try_from(width_bytes)
        .map_err(|_| Error::encoding_failed("raster QR width exceeds ESC/POS limits"))?;
    let y_dots = u16::try_from(pixel_dim)
        .map_err(|_| Error::encoding_failed("raster QR height exceeds ESC/POS limits"))?;

    let [xl, xh] = x_bytes.to_le_bytes();
    let [yl, yh] = y_dots.to_le_bytes();

    // GS v 0 m xL xH yL yH d1..dk (m = 0: normal density)
    out.extend_from_slice(&[GS, b'v', b'0', 0, xl, xh, yl, yh]);

    let mut row_buf = vec![0u8; width_bytes];
    for my in 0..total_modules {
        row_buf.fill(0);
        #[allow(clippy::cast_possible_truncation, clippy::cast_possible_wrap)]
        let qy = my as i32 - QUIET_ZONE;

        for mx in 0..total_modules {
            #[allow(clippy::cast_possible_truncation, clippy::cast_possible_wrap)]
            let qx = mx as i32 - QUIET_ZONE;
            if code.get_module(qx, qy) {
                let start_x = mx * scale;
                for dx in 0..scale {
                    let px = start_x + dx;
                    row_buf[px / 8] |= 0x80 >> (px % 8);
                }
            }
        }

        // Repeat each module row `scale` times vertically.
        for _ in 0..scale {
            out.extend_from_slice(&row_buf);
        }
    }

    Ok(())
}
