//! ESC/POS hardware control commands: cutter, cash drawer, buzzer, self-test, and status.

use crate::error::{Error, Result};
use crate::escpos::command::{self, DLE, ESC, GS, US};

/// Paper cutter mode (`GS V m`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum CutMode {
    /// Full cut (`GS V 0`).
    Full,
    /// Partial cut (`GS V 1`, default).
    #[default]
    Partial,
}

/// Options for [`cut`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CutOptions {
    /// Full or partial cut (default: [`CutMode::Partial`]).
    pub mode: CutMode,
    /// Number of lines to feed before cutting so the last line clears the blade (default: `3`).
    pub feed_lines: u8,
}

impl Default for CutOptions {
    fn default() -> Self {
        Self {
            mode: CutMode::Partial,
            feed_lines: 3,
        }
    }
}

/// Builds an ESC/POS feed + paper cut byte sequence.
#[must_use]
pub fn cut(options: CutOptions) -> Vec<u8> {
    let mut out = Vec::with_capacity(6);
    if options.feed_lines > 0 {
        out.extend_from_slice(&command::feed_lines(options.feed_lines));
    }
    let mode_byte = match options.mode {
        CutMode::Full => 0x00,
        CutMode::Partial => 0x01,
    };
    out.extend_from_slice(&[GS, b'V', mode_byte]);
    out
}

/// Cash drawer connector pin (`ESC p m`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
#[repr(u8)]
pub enum DrawerPin {
    /// Drawer kick-out connector pin 2 (`0`, default).
    #[default]
    Pin2 = 0,
    /// Drawer kick-out connector pin 5 (`1`).
    Pin5 = 1,
}

/// Options for [`drawer`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DrawerOptions {
    /// Connector pin (default: [`DrawerPin::Pin2`]).
    pub pin: DrawerPin,
    /// Pulse ON duration in milliseconds (default: `100`, encoded in 2ms units up to 510ms).
    pub on_ms: u16,
    /// Pulse OFF duration in milliseconds (default: `200`, encoded in 2ms units up to 510ms).
    pub off_ms: u16,
}

impl Default for DrawerOptions {
    fn default() -> Self {
        Self {
            pin: DrawerPin::Pin2,
            on_ms: 100,
            off_ms: 200,
        }
    }
}

/// `ESC p m t1 t2` — Generates a cash drawer kick-out pulse.
#[must_use]
pub fn drawer(options: DrawerOptions) -> [u8; 5] {
    #[allow(clippy::cast_possible_truncation)]
    let t1 = (options.on_ms / 2).min(255) as u8;
    #[allow(clippy::cast_possible_truncation)]
    let t2 = (options.off_ms / 2).min(255) as u8;
    [ESC, b'p', options.pin as u8, t1, t2]
}

/// `ESC B n t` — Sounds the internal printer buzzer.
///
/// Both `count` and `duration_units` (each unit ≈ 50–100ms depending on printer)
/// must be in `1..=9`.
pub fn beep(count: u8, duration_units: u8) -> Result<[u8; 4]> {
    if !(1..=9).contains(&count) || !(1..=9).contains(&duration_units) {
        return Err(Error::invalid_argument(format!(
            "beep count and duration_units must be in 1..=9, got ({count}, {duration_units})"
        )));
    }
    Ok([ESC, b'B', count, duration_units])
}

/// `US DC1 0x04` — Prints the printer's built-in self-test page.
#[must_use]
pub const fn self_test() -> [u8; 3] {
    [US, 0x11, 0x04]
}

/// Real-time status query category (`DLE EOT n`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum StatusRequest {
    /// Printer status (`n = 1`: online, drawer kick-out).
    Printer = 1,
    /// Offline cause status (`n = 2`: cover open, paper feed button).
    Offline = 2,
    /// Error cause status (`n = 3`: cutter error, unrecoverable error).
    Error = 3,
    /// Continuous paper sensor status (`n = 4`: paper near-end / paper out).
    PaperRoll = 4,
}

/// `DLE EOT n` — Requests real-time status from the printer over two-way SPP.
#[must_use]
pub const fn status(request: StatusRequest) -> [u8; 3] {
    [DLE, 0x04, request as u8]
}
