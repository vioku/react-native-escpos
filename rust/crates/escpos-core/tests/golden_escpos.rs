//! Golden byte tests for `escpos-core` ESC/POS command builders.

use escpos_core::escpos::barcode::{BarcodeFormat, BarcodeOptions, HriPosition, barcode};
use escpos_core::escpos::command::{self, Align, Font, TextSize, Underline};
use escpos_core::escpos::hardware::{
    CutMode, CutOptions, DrawerOptions, DrawerPin, StatusRequest, beep, cut, drawer, self_test,
    status,
};
use escpos_core::escpos::qr::{QrLevel, QrMode, QrOptions, qr};
use escpos_core::escpos::text::{TextOptions, text};
use escpos_core::layout::{RowOptions, TableColumn, TableSpec, hr, row, table};
use escpos_core::{Encoding, ErrorCode, PaperConfig};

#[test]
fn golden_init_and_feed() {
    assert_eq!(command::init(), [0x1B, b'@']);
    assert_eq!(command::lf(), [0x0A]);
    assert_eq!(command::feed_lines(3), [0x1B, b'd', 3]);
    assert_eq!(command::feed_dots(24), [0x1B, b'J', 24]);
}

#[test]
fn golden_plain_text_has_no_redundant_commands() {
    let bytes = text("Hello", &TextOptions::default()).unwrap();
    assert_eq!(bytes, b"Hello\n");
}

#[test]
fn golden_styled_text_is_self_closing() {
    let opts = TextOptions {
        align: Align::Center,
        bold: true,
        underline: Underline::Single,
        invert: true,
        rotate: true,
        font: Font::B,
        size: TextSize::new(2, 3).unwrap(),
        encoding: Encoding::Cp1252,
        ..TextOptions::default()
    };

    let bytes = text("€10", &opts).unwrap();

    let mut expected = Vec::new();
    // Open commands
    expected.extend_from_slice(&[0x1B, b't', 16]); // CP1252
    expected.extend_from_slice(&[0x1B, b'a', 1]); // Center
    expected.extend_from_slice(&[0x1B, b'M', 1]); // Font B
    expected.extend_from_slice(&[0x1B, b'E', 1]); // Bold on
    expected.extend_from_slice(&[0x1B, b'-', 1]); // Underline single
    expected.extend_from_slice(&[0x1D, b'B', 1]); // Invert on
    expected.extend_from_slice(&[0x1B, b'V', 1]); // Rotate 90 on
    expected.extend_from_slice(&[0x1D, b'!', 0x12]); // 2x width, 3x height
    // Payload + LF
    expected.extend_from_slice(&[0x80, b'1', b'0', 0x0A]);
    // Self-closing resets
    expected.extend_from_slice(&[0x1D, b'!', 0x00]);
    expected.extend_from_slice(&[0x1B, b'V', 0]);
    expected.extend_from_slice(&[0x1D, b'B', 0]);
    expected.extend_from_slice(&[0x1B, b'-', 0]);
    expected.extend_from_slice(&[0x1B, b'E', 0]);
    expected.extend_from_slice(&[0x1B, b'M', 0]);
    expected.extend_from_slice(&[0x1B, b'a', 0]);
    expected.extend_from_slice(&[0x1B, b't', 0]);

    assert_eq!(bytes, expected);
}

#[test]
fn golden_qr_native_model2() {
    let bytes = qr(
        "HI",
        &QrOptions {
            size: 6,
            level: QrLevel::M,
            align: Align::Center,
            mode: QrMode::Native,
        },
    )
    .unwrap();

    let mut expected = Vec::new();
    expected.extend_from_slice(&[0x1B, b'a', 1]);
    expected.extend_from_slice(&[0x1D, b'(', b'k', 4, 0, 49, 65, 50, 0]);
    expected.extend_from_slice(&[0x1D, b'(', b'k', 3, 0, 49, 67, 6]);
    expected.extend_from_slice(&[0x1D, b'(', b'k', 3, 0, 49, 69, 49]);
    expected.extend_from_slice(&[0x1D, b'(', b'k', 5, 0, 49, 80, 48, b'H', b'I']);
    expected.extend_from_slice(&[0x1D, b'(', b'k', 3, 0, 49, 81, 48]);
    expected.extend_from_slice(&[0x1B, b'a', 0]);

    assert_eq!(bytes, expected);
}

#[test]
fn golden_qr_raster_emits_valid_gs_v_0_header_and_length() {
    let bytes = qr(
        "https://github.com/vioku/react-native-escpos",
        &QrOptions {
            size: 4,
            level: QrLevel::L,
            align: Align::Left,
            mode: QrMode::Raster,
        },
    )
    .unwrap();

    // Starts with GS v 0 0 xL xH yL yH
    assert_eq!(&bytes[0..4], &[0x1D, b'v', b'0', 0x00]);
    let x_bytes = usize::from(u16::from_le_bytes([bytes[4], bytes[5]]));
    let y_dots = usize::from(u16::from_le_bytes([bytes[6], bytes[7]]));
    assert!(x_bytes > 0);
    assert!(y_dots > 0);
    // Payload length must match x_bytes * y_dots exactly.
    assert_eq!(bytes.len(), 8 + x_bytes * y_dots);
    // Quiet zone top row must be all zeros (white).
    assert!(bytes[8..8 + x_bytes].iter().all(|&b| b == 0));
    // Must contain dark modules inside the QR area.
    assert!(bytes[8..].iter().any(|&b| b != 0));
}

#[test]
fn golden_barcode_code128_auto_prepends_code_b() {
    let bytes = barcode(
        "INV-01",
        &BarcodeOptions {
            format: BarcodeFormat::Code128,
            width: 3,
            height: 80,
            hri_position: HriPosition::Below,
            hri_font: Font::A,
            align: Align::Center,
        },
    )
    .unwrap();

    let mut expected = Vec::new();
    expected.extend_from_slice(&[0x1B, b'a', 1]);
    expected.extend_from_slice(&[0x1D, b'w', 3]);
    expected.extend_from_slice(&[0x1D, b'h', 80]);
    expected.extend_from_slice(&[0x1D, b'f', 0]);
    expected.extend_from_slice(&[0x1D, b'H', 2]);
    expected.extend_from_slice(&[0x1D, b'k', 73, 8]);
    expected.extend_from_slice(b"{BINV-01");
    expected.extend_from_slice(&[0x1B, b'a', 0]);

    assert_eq!(bytes, expected);
}

#[test]
fn golden_hardware_commands() {
    assert_eq!(
        cut(CutOptions::default()),
        vec![0x1B, b'd', 3, 0x1D, b'V', 0x01]
    );
    assert_eq!(
        cut(CutOptions {
            mode: CutMode::Full,
            feed_lines: 0
        }),
        vec![0x1D, b'V', 0x00]
    );
    assert_eq!(
        drawer(DrawerOptions {
            pin: DrawerPin::Pin5,
            on_ms: 100,
            off_ms: 200
        }),
        [0x1B, b'p', 1, 50, 100]
    );
    assert_eq!(beep(2, 3).unwrap(), [0x1B, b'B', 2, 3]);
    assert_eq!(beep(0, 3).unwrap_err().code(), ErrorCode::InvalidArgument);
    assert_eq!(self_test(), [0x1F, 0x11, 0x04]);
    assert_eq!(status(StatusRequest::PaperRoll), [0x10, 0x04, 4]);
}

#[test]
fn golden_hr_row_and_table() {
    let rule = hr('=', PaperConfig::Mm58).unwrap();
    assert_eq!(rule, format!("{}\n", "=".repeat(32)).as_bytes());

    let r = row("Kopi Susu x2", "Rp 36.000", &RowOptions::default()).unwrap();
    assert_eq!(r, b"Kopi Susu x2           Rp 36.000\n");

    let spec = TableSpec {
        columns: vec![
            TableColumn {
                width: None,
                align: Align::Left,
                header: Some("Item".into()),
            },
            TableColumn {
                width: Some(3),
                align: Align::Right,
                header: Some("Qty".into()),
            },
            TableColumn {
                width: Some(10),
                align: Align::Right,
                header: Some("Subtotal".into()),
            },
        ],
        rows: vec![vec!["Kopi Susu".into(), "2".into(), "Rp 36.000".into()]],
        paper: PaperConfig::Mm58,
        separator: Some('-'),
        ..TableSpec::default()
    };

    let bytes = table(&spec).unwrap();
    let rendered = String::from_utf8(bytes).unwrap();
    assert!(rendered.contains("Item"));
    assert!(rendered.contains(&"-".repeat(32)));
    assert!(rendered.contains("Kopi Susu           2  Rp 36.000\n"));
}
