//! JSON deserializers for variable-length structured specs (`TableSpec` and `LabelSpec`).

use escpos_core::escpos::command::Align;
use escpos_core::escpos::qr::QrLevel;
use escpos_core::image::TscBitmapMode;
use escpos_core::layout::{TableColumn, TableSpec, table};
use escpos_core::tsc::{
    LabelElement, LabelPaper, LabelSpec, TscDirection, TscImageData, TscRotation, encode_label,
};
use escpos_core::{Encoding, Error, PaperConfig, Result};
use serde::Deserialize;

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct JsonTableSpec {
    columns: Vec<JsonTableColumn>,
    rows: Vec<Vec<String>>,
    #[serde(default = "default_dots")]
    dots_per_line: u16,
    #[serde(default = "default_chars")]
    chars_per_line: u16,
    separator: Option<String>,
    #[serde(default = "default_gap")]
    column_gap: usize,
    #[serde(default = "default_true")]
    header_bold: bool,
    #[serde(default = "default_encoding")]
    encoding: String,
    code_page_number: Option<u8>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct JsonTableColumn {
    width: Option<u16>,
    #[serde(default)]
    align: String,
    header: Option<String>,
}

const fn default_dots() -> u16 {
    384
}
const fn default_chars() -> u16 {
    32
}
const fn default_gap() -> usize {
    1
}
const fn default_true() -> bool {
    true
}
fn default_encoding() -> String {
    "cp437".to_string()
}

pub(crate) fn encode_table_from_json(json: &str) -> Result<Vec<u8>> {
    let raw: JsonTableSpec = serde_json::from_str(json)
        .map_err(|err| Error::invalid_argument(format!("invalid table JSON: {err}")))?;

    let mut columns = Vec::with_capacity(raw.columns.len());
    for col in raw.columns {
        let align = match col.align.as_str() {
            "" | "left" => Align::Left,
            "center" => Align::Center,
            "right" => Align::Right,
            other => {
                return Err(Error::invalid_argument(format!(
                    "invalid column align: '{other}'"
                )));
            }
        };
        columns.push(TableColumn {
            width: col.width,
            align,
            header: col.header,
        });
    }

    let separator = match raw.separator {
        Some(s) if !s.is_empty() => s.chars().next(),
        _ => None,
    };

    let spec = TableSpec {
        columns,
        rows: raw.rows,
        paper: PaperConfig::Custom {
            dots_per_line: raw.dots_per_line,
            chars_per_line: raw.chars_per_line,
        },
        separator,
        column_gap: raw.column_gap,
        header_bold: raw.header_bold,
        encoding: Encoding::parse(&raw.encoding)?,
        code_page_number: raw.code_page_number,
    };

    table(&spec)
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct JsonLabelSpec {
    paper: JsonLabelPaper,
    density: Option<u8>,
    speed: Option<u8>,
    direction: Option<u8>,
    reference: Option<[u16; 2]>,
    tear: Option<bool>,
    peel: Option<bool>,
    cutter: Option<bool>,
    sound: Option<[u16; 2]>,
    #[serde(default = "default_one")]
    copies: u16,
    #[serde(default = "default_encoding")]
    encoding: String,
    elements: Vec<JsonLabelElement>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
#[allow(clippy::struct_field_names)]
struct JsonLabelPaper {
    width_mm: u16,
    height_mm: u16,
    #[serde(default = "default_two")]
    gap_mm: u16,
    #[serde(default)]
    gap_offset_mm: u16,
}

#[derive(Debug, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
enum JsonLabelElement {
    Text {
        text: String,
        x: u16,
        y: u16,
        #[serde(default = "default_tsc_font")]
        font: String,
        #[serde(default)]
        rotate: u16,
        #[serde(default = "default_scale")]
        x_scale: u8,
        #[serde(default = "default_scale")]
        y_scale: u8,
    },
    Qr {
        data: String,
        x: u16,
        y: u16,
        #[serde(default = "default_cell_width", rename = "cellWidth")]
        cell_width: u8,
        #[serde(default = "default_qr_level")]
        level: String,
        #[serde(default)]
        rotate: u16,
    },
    Barcode {
        data: String,
        x: u16,
        y: u16,
        format: String,
        #[serde(default = "default_barcode_height")]
        height: u16,
        #[serde(default = "default_true")]
        readable: bool,
        #[serde(default)]
        rotate: u16,
        #[serde(default = "default_bar_w")]
        narrow: u8,
        #[serde(default = "default_bar_w")]
        wide: u8,
    },
    Image {
        base64: String,
        x: u16,
        y: u16,
        width: u16,
        #[serde(default)]
        mode: String,
    },
    Box {
        x: u16,
        y: u16,
        x2: u16,
        y2: u16,
        #[serde(default = "default_two")]
        thickness: u16,
    },
    Bar {
        x: u16,
        y: u16,
        width: u16,
        height: u16,
    },
    Erase {
        x: u16,
        y: u16,
        width: u16,
        height: u16,
    },
    Reverse {
        x: u16,
        y: u16,
        width: u16,
        height: u16,
    },
}

const fn default_one() -> u16 {
    1
}
const fn default_two() -> u16 {
    2
}
const fn default_scale() -> u8 {
    1
}
const fn default_cell_width() -> u8 {
    4
}
const fn default_barcode_height() -> u16 {
    60
}
const fn default_bar_w() -> u8 {
    2
}
fn default_tsc_font() -> String {
    "3".to_string()
}
fn default_qr_level() -> String {
    "M".to_string()
}

fn parse_rotation(deg: u16) -> Result<TscRotation> {
    match deg {
        0 => Ok(TscRotation::Deg0),
        90 => Ok(TscRotation::Deg90),
        180 => Ok(TscRotation::Deg180),
        270 => Ok(TscRotation::Deg270),
        other => Err(Error::invalid_argument(format!(
            "invalid TSC rotation: {other} (expected 0, 90, 180, or 270)"
        ))),
    }
}

pub(crate) fn encode_tsc_label_from_json(json: &str) -> Result<Vec<u8>> {
    let raw: JsonLabelSpec = serde_json::from_str(json)
        .map_err(|err| Error::invalid_argument(format!("invalid TSC label JSON: {err}")))?;

    let direction = match raw.direction {
        None => None,
        Some(0) => Some(TscDirection::Forward),
        Some(1) => Some(TscDirection::Backward),
        Some(v) => {
            return Err(Error::invalid_argument(format!(
                "invalid TSC direction: {v}"
            )));
        }
    };

    let sound = match raw.sound {
        None => None,
        Some([level, interval]) => {
            let level_u8 = u8::try_from(level)
                .map_err(|_| Error::invalid_argument(format!("invalid sound level: {level}")))?;
            Some((level_u8, interval))
        }
    };

    let mut elements = Vec::with_capacity(raw.elements.len());
    for elem in raw.elements {
        elements.push(convert_element(elem)?);
    }

    let spec = LabelSpec {
        paper: LabelPaper {
            width_mm: raw.paper.width_mm,
            height_mm: raw.paper.height_mm,
            gap_mm: raw.paper.gap_mm,
            gap_offset_mm: raw.paper.gap_offset_mm,
        },
        density: raw.density,
        speed: raw.speed,
        direction,
        reference: raw.reference.map(|[x, y]| (x, y)),
        tear: raw.tear,
        peel: raw.peel,
        cutter: raw.cutter,
        sound,
        copies: raw.copies,
        encoding: Encoding::parse(&raw.encoding)?,
        elements,
    };

    encode_label(&spec)
}

#[allow(clippy::too_many_lines)]
fn convert_element(elem: JsonLabelElement) -> Result<LabelElement> {
    match elem {
        JsonLabelElement::Text {
            text,
            x,
            y,
            font,
            rotate,
            x_scale,
            y_scale,
        } => Ok(LabelElement::Text {
            text,
            x,
            y,
            font,
            rotation: parse_rotation(rotate)?,
            x_scale,
            y_scale,
        }),
        JsonLabelElement::Qr {
            data,
            x,
            y,
            cell_width,
            level,
            rotate,
        } => {
            let qr_level = match level.as_str() {
                "L" => QrLevel::L,
                "M" => QrLevel::M,
                "Q" => QrLevel::Q,
                "H" => QrLevel::H,
                other => {
                    return Err(Error::invalid_argument(format!(
                        "invalid TSC QR level: '{other}'"
                    )));
                }
            };
            Ok(LabelElement::Qr {
                data,
                x,
                y,
                cell_width,
                level: qr_level,
                rotation: parse_rotation(rotate)?,
            })
        }
        JsonLabelElement::Barcode {
            data,
            x,
            y,
            format,
            height,
            readable,
            rotate,
            narrow,
            wide,
        } => Ok(LabelElement::Barcode {
            data,
            x,
            y,
            format,
            height,
            readable,
            rotation: parse_rotation(rotate)?,
            narrow,
            wide,
        }),
        JsonLabelElement::Image {
            base64,
            x,
            y,
            width,
            mode,
        } => {
            let bmp_mode = match mode.as_str() {
                "" | "overwrite" => TscBitmapMode::Overwrite,
                "or" => TscBitmapMode::Or,
                "xor" => TscBitmapMode::Xor,
                other => {
                    return Err(Error::invalid_argument(format!(
                        "invalid TSC bitmap mode: '{other}'"
                    )));
                }
            };
            Ok(LabelElement::Image {
                source: TscImageData::Base64(base64),
                x,
                y,
                width,
                mode: bmp_mode,
            })
        }
        JsonLabelElement::Box {
            x,
            y,
            x2,
            y2,
            thickness,
        } => Ok(LabelElement::Box {
            x,
            y,
            x2,
            y2,
            thickness,
        }),
        JsonLabelElement::Bar {
            x,
            y,
            width,
            height,
        } => Ok(LabelElement::Bar {
            x,
            y,
            width,
            height,
        }),
        JsonLabelElement::Erase {
            x,
            y,
            width,
            height,
        } => Ok(LabelElement::Erase {
            x,
            y,
            width,
            height,
        }),
        JsonLabelElement::Reverse {
            x,
            y,
            width,
            height,
        } => Ok(LabelElement::Reverse {
            x,
            y,
            width,
            height,
        }),
    }
}
