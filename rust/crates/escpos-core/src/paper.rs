//! Paper size and printable width configuration.

use crate::error::{Error, Result};

/// Standard thermal printer paper width presets or custom dimensions.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum PaperConfig {
    /// Standard 58mm roll (384 dots/line, 32 Font-A chars/line).
    #[default]
    Mm58,
    /// Standard 80mm roll (576 dots/line, 48 Font-A chars/line).
    Mm80,
    /// Custom paper dimensions for non-standard printers or Font-B layouts.
    Custom {
        /// Printable width in dots (pixels), e.g. `384` or `576`.
        dots_per_line: u16,
        /// Printable width in monospaced characters, e.g. `32`, `42`, or `48`.
        chars_per_line: u16,
    },
}

impl PaperConfig {
    /// Printable width in dots (pixels).
    #[must_use]
    pub const fn dots_per_line(self) -> u16 {
        match self {
            Self::Mm58 => 384,
            Self::Mm80 => 576,
            Self::Custom { dots_per_line, .. } => dots_per_line,
        }
    }

    /// Printable width in standard Font-A characters.
    #[must_use]
    pub const fn chars_per_line(self) -> u16 {
        match self {
            Self::Mm58 => 32,
            Self::Mm80 => 48,
            Self::Custom { chars_per_line, .. } => chars_per_line,
        }
    }

    /// Validates that custom dimensions are non-zero.
    pub fn validate(self) -> Result<Self> {
        if self.dots_per_line() == 0 {
            return Err(Error::invalid_argument(
                "paper dots_per_line must be greater than 0",
            ));
        }
        if self.chars_per_line() == 0 {
            return Err(Error::invalid_argument(
                "paper chars_per_line must be greater than 0",
            ));
        }
        Ok(self)
    }
}
