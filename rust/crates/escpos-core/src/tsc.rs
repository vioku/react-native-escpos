//! TSPL / TSC thermal label printer command encoder.

use crate::encoding::{Encoding, encode_text};
use crate::error::{Error, Result};
use crate::escpos::qr::QrLevel;
use crate::image::{ImageOptions, ImageSource, RasterImage, TscBitmapMode, prepare_image};

/// Clockwise rotation angle in degrees for TSC label elements.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
#[repr(u16)]
pub enum TscRotation {
    /// 0 degrees (default).
    #[default]
    Deg0 = 0,
    /// 90 degrees clockwise.
    Deg90 = 90,
    /// 180 degrees.
    Deg180 = 180,
    /// 270 degrees clockwise.
    Deg270 = 270,
}

/// Printout feed direction (`DIRECTION n`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
#[repr(u8)]
pub enum TscDirection {
    /// Normal forward direction (`0`, default).
    #[default]
    Forward = 0,
    /// Reversed direction (`1`).
    Backward = 1,
}

/// Physical label paper dimensions in millimeters.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LabelPaper {
    /// Label width in millimeters (must be > 0).
    pub width_mm: u16,
    /// Label height in millimeters (must be > 0).
    pub height_mm: u16,
    /// Vertical gap between labels in millimeters (default: `2`).
    pub gap_mm: u16,
    /// Gap offset in millimeters (default: `0`).
    pub gap_offset_mm: u16,
}

impl LabelPaper {
    /// Creates a label paper definition with default 2mm gap and 0mm offset.
    #[must_use]
    pub const fn new(width_mm: u16, height_mm: u16) -> Self {
        Self {
            width_mm,
            height_mm,
            gap_mm: 2,
            gap_offset_mm: 0,
        }
    }
}

/// Image payload for a [`LabelElement::Image`] element.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TscImageData {
    /// Raw encoded PNG or JPEG bytes.
    Bytes(Vec<u8>),
    /// Base64-encoded PNG or JPEG string.
    Base64(String),
    /// Pre-decoded [`RasterImage`] (zero decode cost).
    Prepared(RasterImage),
}

/// A single drawable element on a TSC label.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LabelElement {
    /// Text string (`TEXT x,y,"font",rotation,x_scale,y_scale,"text"`).
    Text {
        /// Text content to render.
        text: String,
        /// X coordinate in dots.
        x: u16,
        /// Y coordinate in dots.
        y: u16,
        /// Built-in TSC font name (e.g. `"1"`..`"8"`, `"TSS24.BF2"`, default `"3"`).
        font: String,
        /// Clockwise rotation.
        rotation: TscRotation,
        /// Horizontal scale multiplier (`1..=10`).
        x_scale: u8,
        /// Vertical scale multiplier (`1..=10`).
        y_scale: u8,
    },
    /// QR code (`QRCODE x,y,ECC,cell_width,A,rotation,M2,S7,"data"`).
    Qr {
        /// QR payload string.
        data: String,
        /// X coordinate in dots.
        x: u16,
        /// Y coordinate in dots.
        y: u16,
        /// Cell width in dots (`1..=10`).
        cell_width: u8,
        /// Error correction level.
        level: QrLevel,
        /// Clockwise rotation.
        rotation: TscRotation,
    },
    /// 1D barcode (`BARCODE x,y,"format",height,readable,rotation,narrow,wide,"data"`).
    Barcode {
        /// Barcode payload string.
        data: String,
        /// X coordinate in dots.
        x: u16,
        /// Y coordinate in dots.
        y: u16,
        /// TSPL barcode type identifier (e.g. `"128"`, `"EAN13"`, `"39"`).
        format: String,
        /// Barcode height in dots.
        height: u16,
        /// Print human-readable text below the barcode.
        readable: bool,
        /// Clockwise rotation.
        rotation: TscRotation,
        /// Narrow bar width in dots (default: `2`).
        narrow: u8,
        /// Wide bar width in dots (default: `2`).
        wide: u8,
    },
    /// Monochrome bitmap (`BITMAP x,y,width_bytes,height,mode,<bytes>`).
    Image {
        /// Image source or pre-encoded [`RasterImage`].
        source: TscImageData,
        /// X coordinate in dots.
        x: u16,
        /// Y coordinate in dots.
        y: u16,
        /// Target width in dots (ignored when `source` is [`TscImageData::Prepared`]).
        width: u16,
        /// Draw mode (`OVERWRITE`, `OR`, `XOR`).
        mode: TscBitmapMode,
    },
    /// Outline rectangle (`BOX x,y,x2,y2,thickness`).
    Box {
        /// Top-left X coordinate in dots.
        x: u16,
        /// Top-left Y coordinate in dots.
        y: u16,
        /// Bottom-right X coordinate in dots.
        x2: u16,
        /// Bottom-right Y coordinate in dots.
        y2: u16,
        /// Border thickness in dots (must be >= 1).
        thickness: u16,
    },
    /// Solid filled bar (`BAR x,y,width,height`).
    Bar {
        /// Top-left X coordinate in dots.
        x: u16,
        /// Top-left Y coordinate in dots.
        y: u16,
        /// Bar width in dots.
        width: u16,
        /// Bar height in dots.
        height: u16,
    },
    /// Clears a rectangular region (`ERASE x,y,width,height`).
    Erase {
        /// Top-left X coordinate in dots.
        x: u16,
        /// Top-left Y coordinate in dots.
        y: u16,
        /// Region width in dots.
        width: u16,
        /// Region height in dots.
        height: u16,
    },
    /// Inverts a rectangular region (`REVERSE x,y,width,height`).
    Reverse {
        /// Top-left X coordinate in dots.
        x: u16,
        /// Top-left Y coordinate in dots.
        y: u16,
        /// Region width in dots.
        width: u16,
        /// Region height in dots.
        height: u16,
    },
}

/// Complete specification for a single TSC label print job.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LabelSpec {
    /// Physical label dimensions.
    pub paper: LabelPaper,
    /// Print density (`0..=15`).
    pub density: Option<u8>,
    /// Print speed (typically `1..=6` inches/sec depending on printer).
    pub speed: Option<u8>,
    /// Feed direction (`0` or `1`).
    pub direction: Option<TscDirection>,
    /// Origin reference offset `(x, y)` in dots.
    pub reference: Option<(u16, u16)>,
    /// Enable/disable tear-off mode (`SET TEAR ON/OFF`).
    pub tear: Option<bool>,
    /// Enable/disable peel-off mode (`SET PEEL ON/OFF`).
    pub peel: Option<bool>,
    /// Enable/disable cutter (`SET CUTTER ON/OFF`).
    pub cutter: Option<bool>,
    /// Optional buzzer `(level 0..=9, interval_ms)`.
    pub sound: Option<(u8, u16)>,
    /// Number of label copies to print (default: `1`, must be >= 1).
    pub copies: u16,
    /// Text encoding for TSPL text strings (default: [`Encoding::Cp437`]).
    pub encoding: Encoding,
    /// Ordered list of elements drawn on the label.
    pub elements: Vec<LabelElement>,
}

impl LabelSpec {
    /// Creates a new `LabelSpec` with sensible defaults for `paper`.
    #[must_use]
    pub fn new(paper: LabelPaper) -> Self {
        Self {
            paper,
            density: None,
            speed: None,
            direction: None,
            reference: None,
            tear: None,
            peel: None,
            cutter: None,
            sound: None,
            copies: 1,
            encoding: Encoding::Cp437,
            elements: Vec::new(),
        }
    }
}

/// Encodes a [`LabelSpec`] into a complete TSPL byte sequence ready to send to a TSC printer.
pub fn encode_label(spec: &LabelSpec) -> Result<Vec<u8>> {
    validate_spec(spec)?;

    let mut out = Vec::with_capacity(256);

    push_line(
        &mut out,
        &format!(
            "SIZE {} mm,{} mm",
            spec.paper.width_mm, spec.paper.height_mm
        ),
    );
    push_line(
        &mut out,
        &format!(
            "GAP {} mm,{} mm",
            spec.paper.gap_mm, spec.paper.gap_offset_mm
        ),
    );

    if let Some(density) = spec.density {
        push_line(&mut out, &format!("DENSITY {density}"));
    }
    if let Some(speed) = spec.speed {
        push_line(&mut out, &format!("SPEED {speed}"));
    }
    if let Some(direction) = spec.direction {
        push_line(&mut out, &format!("DIRECTION {}", direction as u8));
    }
    if let Some((rx, ry)) = spec.reference {
        push_line(&mut out, &format!("REFERENCE {rx},{ry}"));
    }
    if let Some(tear) = spec.tear {
        push_line(&mut out, if tear { "SET TEAR ON" } else { "SET TEAR OFF" });
    }
    if let Some(peel) = spec.peel {
        push_line(&mut out, if peel { "SET PEEL ON" } else { "SET PEEL OFF" });
    }
    if let Some(cutter) = spec.cutter {
        push_line(
            &mut out,
            if cutter {
                "SET CUTTER ON"
            } else {
                "SET CUTTER OFF"
            },
        );
    }

    push_line(&mut out, "CLS");

    for element in &spec.elements {
        encode_element(element, spec.encoding, &mut out)?;
    }

    if let Some((level, interval)) = spec.sound {
        push_line(&mut out, &format!("SOUND {level},{interval}"));
    }

    push_line(&mut out, &format!("PRINT 1,{}", spec.copies));

    Ok(out)
}

fn validate_spec(spec: &LabelSpec) -> Result<()> {
    if spec.paper.width_mm == 0 || spec.paper.height_mm == 0 {
        return Err(Error::invalid_argument(
            "TSC paper width_mm and height_mm must be > 0",
        ));
    }
    if let Some(density) = spec.density
        && density > 15
    {
        return Err(Error::invalid_argument(format!(
            "TSC density must be in 0..=15, got {density}"
        )));
    }
    if let Some(speed) = spec.speed
        && speed == 0
    {
        return Err(Error::invalid_argument("TSC speed must be >= 1"));
    }
    if spec.copies == 0 {
        return Err(Error::invalid_argument("TSC copies must be >= 1"));
    }
    if let Some((level, _)) = spec.sound
        && level > 9
    {
        return Err(Error::invalid_argument(format!(
            "TSC sound level must be in 0..=9, got {level}"
        )));
    }
    Ok(())
}

fn encode_element(element: &LabelElement, encoding: Encoding, out: &mut Vec<u8>) -> Result<()> {
    match element {
        LabelElement::Text {
            text,
            x,
            y,
            font,
            rotation,
            x_scale,
            y_scale,
        } => {
            if !(1..=10).contains(x_scale) || !(1..=10).contains(y_scale) {
                return Err(Error::invalid_argument(format!(
                    "TSC text scale must be in 1..=10, got ({x_scale}, {y_scale})"
                )));
            }
            let safe_font = sanitize_tspl_string(font);
            let safe_text = sanitize_tspl_string(text);
            let prefix = format!(
                "TEXT {x},{y},\"{safe_font}\",{},{x_scale},{y_scale},\"",
                *rotation as u16
            );
            out.extend_from_slice(prefix.as_bytes());
            out.extend_from_slice(&encode_text(&safe_text, encoding));
            out.extend_from_slice(b"\"\r\n");
        }
        LabelElement::Qr {
            data,
            x,
            y,
            cell_width,
            level,
            rotation,
        } => encode_qr_element(data, *x, *y, *cell_width, *level, *rotation, out)?,
        LabelElement::Barcode {
            data,
            x,
            y,
            format,
            height,
            readable,
            rotation,
            narrow,
            wide,
        } => encode_barcode_element(
            data, *x, *y, format, *height, *readable, *rotation, *narrow, *wide, out,
        )?,
        LabelElement::Image {
            source,
            x,
            y,
            width,
            mode,
        } => encode_image_element(source, *x, *y, *width, *mode, out)?,
        LabelElement::Box {
            x,
            y,
            x2,
            y2,
            thickness,
        } => {
            if *thickness == 0 {
                return Err(Error::invalid_argument("TSC box thickness must be > 0"));
            }
            push_line(out, &format!("BOX {x},{y},{x2},{y2},{thickness}"));
        }
        LabelElement::Bar {
            x,
            y,
            width,
            height,
        } => push_line(out, &format!("BAR {x},{y},{width},{height}")),
        LabelElement::Erase {
            x,
            y,
            width,
            height,
        } => push_line(out, &format!("ERASE {x},{y},{width},{height}")),
        LabelElement::Reverse {
            x,
            y,
            width,
            height,
        } => push_line(out, &format!("REVERSE {x},{y},{width},{height}")),
    }

    Ok(())
}

fn encode_qr_element(
    data: &str,
    x: u16,
    y: u16,
    cell_width: u8,
    level: QrLevel,
    rotation: TscRotation,
    out: &mut Vec<u8>,
) -> Result<()> {
    if data.is_empty() {
        return Err(Error::invalid_argument("TSC QR data must not be empty"));
    }
    if !(1..=10).contains(&cell_width) {
        return Err(Error::invalid_argument(format!(
            "TSC QR cell_width must be in 1..=10, got {cell_width}"
        )));
    }
    let ecc = match level {
        QrLevel::L => 'L',
        QrLevel::M => 'M',
        QrLevel::Q => 'Q',
        QrLevel::H => 'H',
    };
    let safe_data = sanitize_tspl_string(data);
    push_line(
        out,
        &format!(
            "QRCODE {x},{y},{ecc},{cell_width},A,{},M2,S7,\"{safe_data}\"",
            rotation as u16
        ),
    );
    Ok(())
}

#[allow(clippy::too_many_arguments)]
fn encode_barcode_element(
    data: &str,
    x: u16,
    y: u16,
    format: &str,
    height: u16,
    readable: bool,
    rotation: TscRotation,
    narrow: u8,
    wide: u8,
    out: &mut Vec<u8>,
) -> Result<()> {
    if data.is_empty() {
        return Err(Error::invalid_argument(
            "TSC barcode data must not be empty",
        ));
    }
    if height == 0 || narrow == 0 || wide == 0 {
        return Err(Error::invalid_argument(
            "TSC barcode height, narrow, and wide must be > 0",
        ));
    }
    let safe_fmt = sanitize_tspl_string(format);
    let safe_data = sanitize_tspl_string(data);
    let readable_flag = u8::from(readable);
    push_line(
        out,
        &format!(
            "BARCODE {x},{y},\"{safe_fmt}\",{height},{readable_flag},{},{narrow},{wide},\"{safe_data}\"",
            rotation as u16
        ),
    );
    Ok(())
}

fn encode_image_element(
    source: &TscImageData,
    x: u16,
    y: u16,
    width: u16,
    mode: TscBitmapMode,
    out: &mut Vec<u8>,
) -> Result<()> {
    let cmd = match source {
        TscImageData::Prepared(raster) => raster.to_tsc_bitmap_bytes(x, y, mode),
        TscImageData::Bytes(bytes) => {
            let raster = prepare_image(
                ImageSource::Bytes(bytes),
                &ImageOptions {
                    width: Some(width),
                    ..ImageOptions::default()
                },
            )?;
            raster.to_tsc_bitmap_bytes(x, y, mode)
        }
        TscImageData::Base64(b64) => {
            let raster = prepare_image(
                ImageSource::Base64(b64),
                &ImageOptions {
                    width: Some(width),
                    ..ImageOptions::default()
                },
            )?;
            raster.to_tsc_bitmap_bytes(x, y, mode)
        }
    };
    out.extend_from_slice(&cmd);
    Ok(())
}

fn push_line(out: &mut Vec<u8>, line: &str) {
    out.extend_from_slice(line.as_bytes());
    out.extend_from_slice(b"\r\n");
}

/// Escapes `"` and strips CR/LF so user strings cannot inject TSPL commands.
fn sanitize_tspl_string(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for ch in input.chars() {
        match ch {
            '"' => out.push_str("\\[\"]"),
            '\r' | '\n' => out.push(' '),
            other => out.push(other),
        }
    }
    out
}
