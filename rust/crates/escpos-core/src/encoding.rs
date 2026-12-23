//! Character encoding and ESC/POS code page (`ESC t n`) mapping.

use crate::error::{Error, Result};

/// Supported printer text encodings.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Encoding {
    /// PC437 (USA, Standard Europe) — ESC/POS code page `0`.
    #[default]
    Cp437,
    /// PC850 (Multilingual Latin 1) — ESC/POS code page `2`.
    Cp850,
    /// WPC1252 (Windows Latin 1) — ESC/POS code page `16`.
    Cp1252,
    /// GBK (Simplified Chinese).
    Gbk,
    /// Shift-JIS (Japanese).
    ShiftJis,
    /// Raw UTF-8 bytes (for modern printers with UTF-8 mode).
    Utf8,
    /// Automatically pick CP437 for pure ASCII, CP1252 for Latin-1, or UTF-8 otherwise.
    Auto,
}

impl Encoding {
    /// Default ESC/POS `ESC t n` code page number for this encoding, if applicable.
    #[must_use]
    pub const fn default_code_page(self) -> Option<u8> {
        match self {
            Self::Cp437 => Some(0),
            Self::Cp850 => Some(2),
            Self::Cp1252 => Some(16),
            Self::Gbk | Self::ShiftJis | Self::Utf8 | Self::Auto => None,
        }
    }

    /// Resolves `Encoding::Auto` to a concrete encoding for `text`.
    #[must_use]
    pub fn resolve(self, text: &str) -> Self {
        if self != Self::Auto {
            return self;
        }
        if text.is_ascii() {
            return Self::Cp437;
        }
        if text.chars().all(|c| encode_cp1252_char(c).is_some()) {
            return Self::Cp1252;
        }
        Self::Utf8
    }

    /// Parses an encoding identifier string (case-insensitive).
    pub fn parse(name: &str) -> Result<Self> {
        match name.trim().to_ascii_lowercase().as_str() {
            "cp437" | "pc437" => Ok(Self::Cp437),
            "cp850" | "pc850" => Ok(Self::Cp850),
            "cp1252" | "wpc1252" | "windows-1252" => Ok(Self::Cp1252),
            "gbk" | "gb18030" => Ok(Self::Gbk),
            "shift_jis" | "shift-jis" | "sjis" => Ok(Self::ShiftJis),
            "utf8" | "utf-8" => Ok(Self::Utf8),
            "auto" => Ok(Self::Auto),
            other => Err(Error::unsupported_encoding(format!(
                "unsupported encoding: '{other}'"
            ))),
        }
    }
}

/// Encodes `text` into bytes using the given [`Encoding`].
///
/// Unrepresentable characters in single-byte code pages are replaced with `?`.
#[must_use]
pub fn encode_text(text: &str, encoding: Encoding) -> Vec<u8> {
    let resolved = encoding.resolve(text);
    match resolved {
        Encoding::Cp437 => encode_table(text, &CP437_HIGH),
        Encoding::Cp850 => encode_table(text, &CP850_HIGH),
        Encoding::Cp1252 => {
            let (bytes, _, _) = encoding_rs::WINDOWS_1252.encode(text);
            bytes.into_owned()
        }
        Encoding::Gbk => {
            let (bytes, _, _) = encoding_rs::GBK.encode(text);
            bytes.into_owned()
        }
        Encoding::ShiftJis => {
            let (bytes, _, _) = encoding_rs::SHIFT_JIS.encode(text);
            bytes.into_owned()
        }
        Encoding::Utf8 | Encoding::Auto => text.as_bytes().to_vec(),
    }
}

fn encode_cp1252_char(ch: char) -> Option<u8> {
    let mut buf = [0u8; 4];
    let s = ch.encode_utf8(&mut buf);
    let (bytes, _, had_errors) = encoding_rs::WINDOWS_1252.encode(s);
    if !had_errors && bytes.len() == 1 {
        Some(bytes[0])
    } else {
        None
    }
}

fn encode_table(text: &str, high_table: &[char; 128]) -> Vec<u8> {
    let mut out = Vec::with_capacity(text.len());
    for ch in text.chars() {
        if ch.is_ascii() {
            out.push(ch as u8);
        } else if let Some(idx) = high_table.iter().position(|&c| c == ch) {
            #[allow(clippy::cast_possible_truncation)]
            out.push(0x80 + idx as u8);
        } else {
            out.push(b'?');
        }
    }
    out
}

/// Code Page 437 upper half (`0x80..=0xFF`).
const CP437_HIGH: [char; 128] = [
    'Ç', 'ü', 'é', 'â', 'ä', 'à', 'å', 'ç', 'ê', 'ë', 'è', 'ï', 'î', 'ì', 'Ä', 'Å', 'É', 'æ', 'Æ',
    'ô', 'ö', 'ò', 'û', 'ù', 'ÿ', 'Ö', 'Ü', '¢', '£', '¥', '₧', 'ƒ', 'á', 'í', 'ó', 'ú', 'ñ', 'Ñ',
    'ª', 'º', '¿', '⌐', '¬', '½', '¼', '¡', '«', '»', '░', '▒', '▓', '│', '┤', '╡', '╢', '╖', '╕',
    '╣', '║', '╗', '╝', '╜', '╛', '┐', '└', '┴', '┬', '├', '─', '┼', '╞', '╟', '╚', '╔', '╩', '╦',
    '╠', '═', '╬', '╧', '╨', '╤', '╥', '╙', '╘', '╒', '╓', '╫', '╪', '┘', '┌', '█', '▄', '▌', '▐',
    '▀', 'α', 'ß', 'Γ', 'π', 'Σ', 'σ', 'µ', 'τ', 'Φ', 'Θ', 'Ω', 'δ', '∞', 'φ', 'ε', '∩', '≡', '±',
    '≥', '≤', '⌠', '⌡', '÷', '≈', '°', '∙', '·', '√', 'ⁿ', '²', '■', '\u{00A0}',
];

/// Code Page 850 upper half (`0x80..=0xFF`).
const CP850_HIGH: [char; 128] = [
    'Ç', 'ü', 'é', 'â', 'ä', 'à', 'å', 'ç', 'ê', 'ë', 'è', 'ï', 'î', 'ì', 'Ä', 'Å', 'É', 'æ', 'Æ',
    'ô', 'ö', 'ò', 'û', 'ù', 'ÿ', 'Ö', 'Ü', 'ø', '£', 'Ø', '×', 'ƒ', 'á', 'í', 'ó', 'ú', 'ñ', 'Ñ',
    'ª', 'º', '¿', '®', '¬', '½', '¼', '¡', '«', '»', '░', '▒', '▓', '│', '┤', 'Á', 'Â', 'À', '©',
    '╣', '║', '╗', '╝', '¢', '¥', '┐', '└', '┴', '┬', '├', '─', '┼', 'ã', 'Ã', '╚', '╔', '╩', '╦',
    '╠', '═', '╬', '¤', 'ð', 'Ð', 'Ê', 'Ë', 'È', 'ı', 'Í', 'Î', 'Ï', '┘', '┌', '█', '▄', '¦', 'Ì',
    '▀', 'Ó', 'ß', 'Ô', 'Ò', 'õ', 'Õ', 'µ', 'þ', 'Þ', 'Ú', 'Û', 'Ù', 'ý', 'Ý', '¯', '´',
    '\u{00AD}', '±', '‗', '¾', '¶', '§', '÷', '¸', '°', '¨', '·', '¹', '³', '²', '■', '\u{00A0}',
];

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cp437_encodes_ascii_and_extended() {
        assert_eq!(encode_text("Hello", Encoding::Cp437), b"Hello");
        assert_eq!(encode_text("é£°", Encoding::Cp437), vec![0x82, 0x9C, 0xF8]);
    }

    #[test]
    fn cp850_encodes_copyright_and_euro_fallback() {
        assert_eq!(encode_text("©®", Encoding::Cp850), vec![0xB8, 0xA9]);
        assert_eq!(encode_text("€", Encoding::Cp850), b"?");
    }

    #[test]
    fn cp1252_encodes_euro_sign() {
        assert_eq!(encode_text("€10", Encoding::Cp1252), vec![0x80, b'1', b'0']);
    }

    #[test]
    fn auto_resolves_cleanly() {
        assert_eq!(Encoding::Auto.resolve("Rp 50.000"), Encoding::Cp437);
        assert_eq!(Encoding::Auto.resolve("Café €5"), Encoding::Cp1252);
        assert_eq!(Encoding::Auto.resolve("你好"), Encoding::Utf8);
    }
}
