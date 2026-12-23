//! Text wrapping, unicode width calculation, and receipt layout helpers (`hr`, `row`, `table`).

use unicode_width::{UnicodeWidthChar, UnicodeWidthStr};

use crate::encoding::Encoding;
use crate::error::{Error, Result};
use crate::escpos::command::{Align, Font, Underline};
use crate::escpos::text::{TextOptions, text};
use crate::paper::PaperConfig;

/// Returns the monospaced display width of `s` in terminal/printer columns.
#[must_use]
pub fn display_width(s: &str) -> usize {
    UnicodeWidthStr::width(s)
}

/// Wraps `input` into lines whose display width never exceeds `max_width`.
///
/// Preserves explicit `\n` line breaks. Words wider than `max_width` are split
/// cleanly at character boundaries.
#[must_use]
pub fn wrap_text(input: &str, max_width: usize) -> Vec<String> {
    if max_width == 0 {
        return vec![String::new()];
    }

    let mut lines = Vec::new();
    for raw_line in input.split('\n') {
        if raw_line.is_empty() {
            lines.push(String::new());
            continue;
        }
        wrap_single_line(raw_line, max_width, &mut lines);
    }

    if lines.is_empty() {
        lines.push(String::new());
    }
    lines
}

fn wrap_single_line(raw_line: &str, max_width: usize, out: &mut Vec<String>) {
    let mut current = String::new();
    let mut current_width = 0usize;

    for word in raw_line.split_whitespace() {
        let word_width = display_width(word);

        if current.is_empty() {
            if word_width <= max_width {
                current.push_str(word);
                current_width = word_width;
            } else {
                push_broken_word(word, max_width, out, &mut current, &mut current_width);
            }
        } else if current_width + 1 + word_width <= max_width {
            current.push(' ');
            current.push_str(word);
            current_width += 1 + word_width;
        } else {
            out.push(std::mem::take(&mut current));
            current_width = 0;
            if word_width <= max_width {
                current.push_str(word);
                current_width = word_width;
            } else {
                push_broken_word(word, max_width, out, &mut current, &mut current_width);
            }
        }
    }

    if !current.is_empty() || raw_line.chars().all(char::is_whitespace) {
        out.push(current);
    }
}

fn push_broken_word(
    word: &str,
    max_width: usize,
    out: &mut Vec<String>,
    current: &mut String,
    current_width: &mut usize,
) {
    for ch in word.chars() {
        let ch_w = UnicodeWidthChar::width(ch).unwrap_or(0);
        if ch_w > max_width {
            // Skip characters that cannot physically fit on a single column (e.g. wide CJK in width=1).
            continue;
        }
        if *current_width + ch_w > max_width && !current.is_empty() {
            out.push(std::mem::take(current));
            *current_width = 0;
        }
        current.push(ch);
        *current_width += ch_w;
    }
}

/// Pads `s` with ASCII spaces to fit `width` according to `align`.
///
/// If `s` exceeds `width`, it is truncated cleanly so the result never exceeds `width`.
#[must_use]
pub fn pad_cell(s: &str, width: usize, align: Align) -> String {
    let truncated = truncate_to_width(s, width);
    let text_w = display_width(&truncated);
    let pad = width.saturating_sub(text_w);

    match align {
        Align::Left => format!("{truncated}{}", " ".repeat(pad)),
        Align::Right => format!("{}{truncated}", " ".repeat(pad)),
        Align::Center => {
            let left = pad / 2;
            let right = pad - left;
            format!("{}{truncated}{}", " ".repeat(left), " ".repeat(right))
        }
    }
}

/// Truncates `s` so its display width is at most `max_width`.
#[must_use]
pub fn truncate_to_width(s: &str, max_width: usize) -> String {
    let mut out = String::new();
    let mut width = 0usize;
    for ch in s.chars() {
        let ch_w = UnicodeWidthChar::width(ch).unwrap_or(0);
        if width + ch_w > max_width {
            break;
        }
        out.push(ch);
        width += ch_w;
    }
    out
}

/// Builds a horizontal rule line (e.g. `--------------------------------`) filling `paper`.
pub fn hr(ch: char, paper: PaperConfig) -> Result<Vec<u8>> {
    paper.validate()?;
    let ch_w = UnicodeWidthChar::width(ch).unwrap_or(0);
    if ch_w == 0 {
        return Err(Error::invalid_argument(
            "hr character must have non-zero display width",
        ));
    }
    let cols = usize::from(paper.chars_per_line());
    let repeat_count = cols / ch_w;
    let line: String = std::iter::repeat_n(ch, repeat_count).collect();
    text(&line, &TextOptions::default())
}

/// Options for [`row`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RowOptions {
    /// Paper width configuration (default: [`PaperConfig::Mm58`]).
    pub paper: PaperConfig,
    /// Bold row text (default: `false`).
    pub bold: bool,
    /// Underline mode (default: [`Underline::None`]).
    pub underline: Underline,
    /// Reverse white-on-black printing (default: `false`).
    pub invert: bool,
    /// Built-in font selection (default: [`Font::A`]).
    pub font: Font,
    /// Character encoding (default: [`Encoding::Cp437`]).
    pub encoding: Encoding,
    /// Optional explicit `ESC t n` code page number override.
    pub code_page_number: Option<u8>,
    /// Minimum space gap between `left` and `right` (default: `1`).
    pub gap: usize,
}

impl Default for RowOptions {
    fn default() -> Self {
        Self {
            paper: PaperConfig::default(),
            bold: false,
            underline: Underline::None,
            invert: false,
            font: Font::A,
            encoding: Encoding::Cp437,
            code_page_number: None,
            gap: 1,
        }
    }
}

/// Formats a two-column key/value receipt row (`left` on the left, `right` right-aligned).
///
/// If `left` and `right` cannot fit on a single line, `left` wraps cleanly while
/// `right` remains right-aligned on the first line.
#[must_use]
pub fn format_row_lines(left: &str, right: &str, total_width: usize, gap: usize) -> Vec<String> {
    if total_width == 0 {
        return vec![String::new()];
    }

    let right_clean = truncate_to_width(right, total_width);
    let right_w = display_width(&right_clean);
    let left_w = display_width(left);

    if left_w + gap + right_w <= total_width && !left.contains('\n') {
        let spaces = total_width - left_w - right_w;
        return vec![format!("{left}{}{right_clean}", " ".repeat(spaces))];
    }

    // Reserve space for `right` + `gap` on the first line when possible.
    if right_w + gap < total_width {
        let left_col = total_width - right_w - gap;
        let wrapped_left = wrap_text(left, left_col);
        let mut lines = Vec::with_capacity(wrapped_left.len());
        for (idx, chunk) in wrapped_left.into_iter().enumerate() {
            if idx == 0 {
                let chunk_w = display_width(&chunk);
                let spaces = total_width.saturating_sub(chunk_w + right_w);
                lines.push(format!("{chunk}{}{right_clean}", " ".repeat(spaces)));
            } else {
                lines.push(chunk);
            }
        }
        lines
    } else {
        // `right` fills almost the entire line; stack `left` above `right`.
        let mut lines = wrap_text(left, total_width);
        lines.push(pad_cell(&right_clean, total_width, Align::Right));
        lines
    }
}

/// Builds a self-closing ESC/POS byte sequence for a two-column receipt row.
pub fn row(left: &str, right: &str, options: &RowOptions) -> Result<Vec<u8>> {
    options.paper.validate()?;
    let width = usize::from(options.paper.chars_per_line());
    let content = format_row_lines(left, right, width, options.gap).join("\n");
    text(
        &content,
        &TextOptions {
            bold: options.bold,
            underline: options.underline,
            invert: options.invert,
            font: options.font,
            encoding: options.encoding,
            code_page_number: options.code_page_number,
            ..TextOptions::default()
        },
    )
}

/// Column definition inside a [`TableSpec`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TableColumn {
    /// Explicit column width in characters, or `None` to distribute remaining width automatically.
    pub width: Option<u16>,
    /// Text alignment inside this column (default: [`Align::Left`]).
    pub align: Align,
    /// Optional header text for this column.
    pub header: Option<String>,
}

impl TableColumn {
    /// Creates an auto-sized left-aligned column.
    #[must_use]
    pub const fn auto() -> Self {
        Self {
            width: None,
            align: Align::Left,
            header: None,
        }
    }

    /// Creates a fixed-width column with the given alignment.
    #[must_use]
    pub const fn fixed(width: u16, align: Align) -> Self {
        Self {
            width: Some(width),
            align,
            header: None,
        }
    }
}

/// Specification for [`table`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TableSpec {
    /// Column definitions (must be non-empty).
    pub columns: Vec<TableColumn>,
    /// Data rows; each inner slice corresponds to `columns`.
    pub rows: Vec<Vec<String>>,
    /// Paper width configuration (default: [`PaperConfig::Mm58`]).
    pub paper: PaperConfig,
    /// Optional separator character printed below header (e.g. `Some('-')`).
    pub separator: Option<char>,
    /// Spaces between adjacent columns (default: `1`).
    pub column_gap: usize,
    /// Print header row in bold (default: `true`).
    pub header_bold: bool,
    /// Character encoding (default: [`Encoding::Cp437`]).
    pub encoding: Encoding,
    /// Optional explicit `ESC t n` code page number override.
    pub code_page_number: Option<u8>,
}

impl Default for TableSpec {
    fn default() -> Self {
        Self {
            columns: Vec::new(),
            rows: Vec::new(),
            paper: PaperConfig::default(),
            separator: Some('-'),
            column_gap: 1,
            header_bold: true,
            encoding: Encoding::Cp437,
            code_page_number: None,
        }
    }
}

/// Resolves concrete column widths that are guaranteed to fit within `total_width`.
pub fn resolve_column_widths(
    columns: &[TableColumn],
    total_width: usize,
    gap: usize,
) -> Result<Vec<usize>> {
    if columns.is_empty() {
        return Err(Error::invalid_argument(
            "table must have at least one column",
        ));
    }

    let total_gaps = gap.saturating_mul(columns.len().saturating_sub(1));
    if total_gaps + columns.len() > total_width {
        return Err(Error::invalid_argument(format!(
            "table with {} columns and gap {gap} does not fit paper width {total_width}",
            columns.len()
        )));
    }

    let usable = total_width - total_gaps;
    let mut widths = vec![0usize; columns.len()];
    let mut fixed_sum = 0usize;
    let mut auto_indices = Vec::new();

    for (idx, col) in columns.iter().enumerate() {
        if let Some(w) = col.width {
            if w == 0 {
                return Err(Error::invalid_argument("column width must be > 0"));
            }
            let w_usize = usize::from(w);
            widths[idx] = w_usize;
            fixed_sum += w_usize;
        } else {
            auto_indices.push(idx);
        }
    }

    if auto_indices.is_empty() {
        if fixed_sum > usable {
            return Err(Error::invalid_argument(format!(
                "sum of fixed column widths ({fixed_sum}) exceeds usable width ({usable})"
            )));
        }
        return Ok(widths);
    }

    if fixed_sum + auto_indices.len() > usable {
        return Err(Error::invalid_argument(format!(
            "fixed column widths ({fixed_sum}) leave insufficient room for {} auto column(s) in usable width {usable}",
            auto_indices.len()
        )));
    }

    let remaining = usable - fixed_sum;
    let base = remaining / auto_indices.len();
    let extra = remaining % auto_indices.len();

    for (pos, &idx) in auto_indices.iter().enumerate() {
        widths[idx] = base + usize::from(pos < extra);
    }

    Ok(widths)
}

/// Formats a single logical table row into one or more wrapped physical lines.
#[must_use]
pub fn format_table_row(
    cells: &[String],
    widths: &[usize],
    aligns: &[Align],
    gap: usize,
) -> Vec<String> {
    let wrapped_cells: Vec<Vec<String>> = widths
        .iter()
        .enumerate()
        .map(|(i, &w)| {
            let cell = cells.get(i).map_or("", String::as_str);
            wrap_text(cell, w)
        })
        .collect();

    let line_count = wrapped_cells.iter().map(Vec::len).max().unwrap_or(1);
    let spacer = " ".repeat(gap);
    let mut out = Vec::with_capacity(line_count);

    for line_idx in 0..line_count {
        let mut line = String::new();
        for col_idx in 0..widths.len() {
            if col_idx > 0 {
                line.push_str(&spacer);
            }
            let segment = wrapped_cells[col_idx]
                .get(line_idx)
                .map_or("", String::as_str);
            line.push_str(&pad_cell(segment, widths[col_idx], aligns[col_idx]));
        }
        out.push(line);
    }

    out
}

/// Builds a self-closing ESC/POS byte sequence for a multi-column [`TableSpec`].
pub fn table(spec: &TableSpec) -> Result<Vec<u8>> {
    spec.paper.validate()?;
    let total_width = usize::from(spec.paper.chars_per_line());
    let widths = resolve_column_widths(&spec.columns, total_width, spec.column_gap)?;
    let aligns: Vec<Align> = spec.columns.iter().map(|c| c.align).collect();

    let mut out = Vec::new();
    let base_opts = TextOptions {
        encoding: spec.encoding,
        code_page_number: spec.code_page_number,
        ..TextOptions::default()
    };

    let has_header = spec.columns.iter().any(|c| c.header.is_some());
    if has_header {
        let header_cells: Vec<String> = spec
            .columns
            .iter()
            .map(|c| c.header.clone().unwrap_or_default())
            .collect();
        let header_text =
            format_table_row(&header_cells, &widths, &aligns, spec.column_gap).join("\n");
        out.extend_from_slice(&text(
            &header_text,
            &TextOptions {
                bold: spec.header_bold,
                ..base_opts.clone()
            },
        )?);

        if let Some(sep) = spec.separator {
            out.extend_from_slice(&hr(sep, spec.paper)?);
        }
    }

    if !spec.rows.is_empty() {
        let mut body_lines = Vec::new();
        for row_cells in &spec.rows {
            body_lines.extend(format_table_row(
                row_cells,
                &widths,
                &aligns,
                spec.column_gap,
            ));
        }
        let body_text = body_lines.join("\n");
        out.extend_from_slice(&text(&body_text, &base_opts)?);
    }

    Ok(out)
}
