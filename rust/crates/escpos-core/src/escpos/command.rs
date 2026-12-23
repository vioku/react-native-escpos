//! Low-level stateless ESC/POS command byte builders.

use crate::error::{Error, Result};

/// ASCII Escape (`0x1B`).
pub const ESC: u8 = 0x1B;
/// ASCII Group Separator (`0x1D`).
pub const GS: u8 = 0x1D;
/// ASCII File Separator (`0x1C`).
pub const FS: u8 = 0x1C;
/// ASCII Data Link Escape (`0x10`).
pub const DLE: u8 = 0x10;
/// ASCII Unit Separator (`0x1F`).
pub const US: u8 = 0x1F;
/// ASCII Line Feed (`0x0A`).
pub const LF: u8 = 0x0A;

/// Text and element horizontal alignment (`ESC a n`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
#[repr(u8)]
pub enum Align {
    /// Align left (`0`).
    #[default]
    Left = 0,
    /// Align center (`1`).
    Center = 1,
    /// Align right (`2`).
    Right = 2,
}

/// Built-in printer font selection (`ESC M n`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
#[repr(u8)]
pub enum Font {
    /// Standard Font A (typically 12x24 dots).
    #[default]
    A = 0,
    /// Compact Font B (typically 9x17 dots).
    B = 1,
}

/// Underline thickness mode (`ESC - n`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
#[repr(u8)]
pub enum Underline {
    /// No underline (`0`).
    #[default]
    None = 0,
    /// 1-dot underline (`1`).
    Single = 1,
    /// 2-dot underline (`2`).
    Double = 2,
}

/// Character width and height magnification (`GS ! n`), each in `1..=8`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TextSize {
    width: u8,
    height: u8,
}

impl Default for TextSize {
    fn default() -> Self {
        Self {
            width: 1,
            height: 1,
        }
    }
}

impl TextSize {
    /// Normal 1x1 text size.
    pub const NORMAL: Self = Self {
        width: 1,
        height: 1,
    };

    /// Creates a validated `TextSize` where both `width` and `height` are in `1..=8`.
    pub fn new(width: u8, height: u8) -> Result<Self> {
        if !(1..=8).contains(&width) || !(1..=8).contains(&height) {
            return Err(Error::invalid_argument(format!(
                "text size must be in 1..=8, got ({width}, {height})"
            )));
        }
        Ok(Self { width, height })
    }

    /// Creates a uniform `scale x scale` text size in `1..=8`.
    pub fn uniform(scale: u8) -> Result<Self> {
        Self::new(scale, scale)
    }

    /// Returns the horizontal scale (`1..=8`).
    #[must_use]
    pub const fn width(self) -> u8 {
        self.width
    }

    /// Returns the vertical scale (`1..=8`).
    #[must_use]
    pub const fn height(self) -> u8 {
        self.height
    }

    /// Encodes the `GS ! n` parameter byte.
    #[must_use]
    pub const fn to_gs_byte(self) -> u8 {
        ((self.width - 1) << 4) | (self.height - 1)
    }
}

/// `ESC @` — Initialize printer and reset all modes to power-on defaults.
#[must_use]
pub const fn init() -> [u8; 2] {
    [ESC, b'@']
}

/// `LF` — Print buffer and feed one line.
#[must_use]
pub const fn lf() -> [u8; 1] {
    [LF]
}

/// `ESC d n` — Print buffer and feed `lines` lines (`0..=255`).
#[must_use]
pub const fn feed_lines(lines: u8) -> [u8; 3] {
    [ESC, b'd', lines]
}

/// `ESC J n` — Print buffer and feed `dots` vertical motion units (`0..=255`).
#[must_use]
pub const fn feed_dots(dots: u8) -> [u8; 3] {
    [ESC, b'J', dots]
}

/// `ESC a n` — Select horizontal justification.
#[must_use]
pub const fn align(align: Align) -> [u8; 3] {
    [ESC, b'a', align as u8]
}

const fn bool_flag(enabled: bool) -> u8 {
    if enabled { 1 } else { 0 }
}

/// `ESC E n` — Turn emphasized (bold) mode on or off.
#[must_use]
pub const fn bold(enabled: bool) -> [u8; 3] {
    [ESC, b'E', bool_flag(enabled)]
}

/// `ESC - n` — Select underline mode.
#[must_use]
pub const fn underline(mode: Underline) -> [u8; 3] {
    [ESC, b'-', mode as u8]
}

/// `GS B n` — Turn white/black reverse printing mode on or off.
#[must_use]
pub const fn invert(enabled: bool) -> [u8; 3] {
    [GS, b'B', bool_flag(enabled)]
}

/// `ESC V n` — Turn 90-degree clockwise rotation mode on or off.
#[must_use]
pub const fn rotate_90(enabled: bool) -> [u8; 3] {
    [ESC, b'V', bool_flag(enabled)]
}

/// `ESC { n` — Turn upside-down printing mode on or off.
#[must_use]
pub const fn upside_down(enabled: bool) -> [u8; 3] {
    [ESC, b'{', bool_flag(enabled)]
}

/// `ESC M n` — Select character font (`A` or `B`).
#[must_use]
pub const fn font(font: Font) -> [u8; 3] {
    [ESC, b'M', font as u8]
}

/// `GS ! n` — Select character size magnification.
#[must_use]
pub const fn text_size(size: TextSize) -> [u8; 3] {
    [GS, b'!', size.to_gs_byte()]
}

/// `ESC t n` — Select character code table (`0..=255`).
#[must_use]
pub const fn code_page(page: u8) -> [u8; 3] {
    [ESC, b't', page]
}

/// `ESC 2` — Select default line spacing.
#[must_use]
pub const fn line_spacing_default() -> [u8; 2] {
    [ESC, b'2']
}

/// `ESC 3 n` — Set line spacing to `dots` vertical motion units.
#[must_use]
pub const fn line_spacing(dots: u8) -> [u8; 3] {
    [ESC, b'3', dots]
}

/// `GS L nL nH` — Set left margin in dots.
#[must_use]
pub const fn left_margin(dots: u16) -> [u8; 4] {
    let [nl, nh] = dots.to_le_bytes();
    [GS, b'L', nl, nh]
}

/// `GS W nL nH` — Set printing area width in dots.
#[must_use]
pub const fn print_width(dots: u16) -> [u8; 4] {
    let [nl, nh] = dots.to_le_bytes();
    [GS, b'W', nl, nh]
}
