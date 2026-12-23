//! Self-closing stateless ESC/POS text command builder.

use crate::encoding::{Encoding, encode_text};
use crate::error::Result;
use crate::escpos::command::{self, Align, FS, Font, TextSize, Underline};
use crate::layout::wrap_text;

/// Formatting options for [`text`].
#[derive(Debug, Clone, PartialEq, Eq)]
#[allow(clippy::struct_excessive_bools)]
pub struct TextOptions {
    /// Horizontal alignment (default: [`Align::Left`]).
    pub align: Align,
    /// Emphasized / bold text (default: `false`).
    pub bold: bool,
    /// Underline mode (default: [`Underline::None`]).
    pub underline: Underline,
    /// Reverse white-on-black printing (default: `false`).
    pub invert: bool,
    /// 90-degree clockwise rotation (default: `false`).
    pub rotate: bool,
    /// Built-in font selection (default: [`Font::A`]).
    pub font: Font,
    /// Width/height magnification (default: `1x1`).
    pub size: TextSize,
    /// Character encoding (default: [`Encoding::Cp437`]).
    pub encoding: Encoding,
    /// Optional explicit `ESC t n` code page number override.
    pub code_page_number: Option<u8>,
    /// Optional word-wrap column width (in standard characters).
    pub wrap_width: Option<usize>,
    /// Append trailing newline (`LF`) when `true` (default: `true`).
    pub newline: bool,
}

impl Default for TextOptions {
    fn default() -> Self {
        Self {
            align: Align::Left,
            bold: false,
            underline: Underline::None,
            invert: false,
            rotate: false,
            font: Font::A,
            size: TextSize::NORMAL,
            encoding: Encoding::Cp437,
            code_page_number: None,
            wrap_width: None,
            newline: true,
        }
    }
}

/// Builds a self-closing ESC/POS byte sequence for `content`.
///
/// Any formatting attribute enabled by `options` is explicitly reset to its
/// default at the end of the returned byte sequence so subsequent commands
/// never inherit hidden printer state.
pub fn text(content: &str, options: &TextOptions) -> Result<Vec<u8>> {
    let mut out = Vec::with_capacity(content.len() + 24);

    let resolved_encoding = options.encoding.resolve(content);
    let code_page = options
        .code_page_number
        .or_else(|| resolved_encoding.default_code_page());

    if resolved_encoding == Encoding::Gbk {
        out.extend_from_slice(&[FS, b'&']);
    }
    if let Some(page) = code_page
        && page != 0
    {
        out.extend_from_slice(&command::code_page(page));
    }
    if options.align != Align::Left {
        out.extend_from_slice(&command::align(options.align));
    }
    if options.font != Font::A {
        out.extend_from_slice(&command::font(options.font));
    }
    if options.bold {
        out.extend_from_slice(&command::bold(true));
    }
    if options.underline != Underline::None {
        out.extend_from_slice(&command::underline(options.underline));
    }
    if options.invert {
        out.extend_from_slice(&command::invert(true));
    }
    if options.rotate {
        out.extend_from_slice(&command::rotate_90(true));
    }
    if options.size != TextSize::NORMAL {
        out.extend_from_slice(&command::text_size(options.size));
    }

    let formatted = match options.wrap_width {
        Some(width) if width > 0 => {
            let effective_width = (width / usize::from(options.size.width())).max(1);
            wrap_text(content, effective_width).join("\n")
        }
        _ => content.to_string(),
    };

    out.extend_from_slice(&encode_text(&formatted, resolved_encoding));

    if options.newline && !formatted.ends_with('\n') {
        out.extend_from_slice(&command::lf());
    }

    // Self-close: reset every modified formatting attribute back to default.
    if options.size != TextSize::NORMAL {
        out.extend_from_slice(&command::text_size(TextSize::NORMAL));
    }
    if options.rotate {
        out.extend_from_slice(&command::rotate_90(false));
    }
    if options.invert {
        out.extend_from_slice(&command::invert(false));
    }
    if options.underline != Underline::None {
        out.extend_from_slice(&command::underline(Underline::None));
    }
    if options.bold {
        out.extend_from_slice(&command::bold(false));
    }
    if options.font != Font::A {
        out.extend_from_slice(&command::font(Font::A));
    }
    if options.align != Align::Left {
        out.extend_from_slice(&command::align(Align::Left));
    }
    if let Some(page) = code_page
        && page != 0
    {
        out.extend_from_slice(&command::code_page(0));
    }
    if resolved_encoding == Encoding::Gbk {
        out.extend_from_slice(&[FS, b'.']);
    }

    Ok(out)
}
