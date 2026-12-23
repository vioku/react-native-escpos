//! Golden byte tests for `escpos-core` TSC / TSPL label encoder.

use escpos_core::ErrorCode;
use escpos_core::escpos::qr::QrLevel;
use escpos_core::image::TscBitmapMode;
use escpos_core::tsc::{
    LabelElement, LabelPaper, LabelSpec, TscDirection, TscImageData, TscRotation, encode_label,
};

fn make_solid_png(width: u32, height: u32, r: u8, g: u8, b: u8) -> Vec<u8> {
    let mut rgba = Vec::with_capacity((width * height * 4) as usize);
    for _ in 0..(width * height) {
        rgba.extend_from_slice(&[r, g, b, 255]);
    }
    let mut out = Vec::new();
    {
        let mut encoder = png::Encoder::new(&mut out, width, height);
        encoder.set_color(png::ColorType::Rgba);
        encoder.set_depth(png::BitDepth::Eight);
        let mut writer = encoder.write_header().unwrap();
        writer.write_image_data(&rgba).unwrap();
    }
    out
}

#[test]
fn golden_full_tsc_label_with_elements() {
    let mut spec = LabelSpec::new(LabelPaper {
        width_mm: 40,
        height_mm: 30,
        gap_mm: 2,
        gap_offset_mm: 0,
    });
    spec.density = Some(8);
    spec.speed = Some(4);
    spec.direction = Some(TscDirection::Forward);
    spec.reference = Some((0, 0));
    spec.tear = Some(true);
    spec.copies = 2;
    spec.elements = vec![
        LabelElement::Text {
            text: "Kopi Susu".into(),
            x: 10,
            y: 10,
            font: "3".into(),
            rotation: TscRotation::Deg0,
            x_scale: 1,
            y_scale: 1,
        },
        LabelElement::Qr {
            data: "https://github.com/vioku/react-native-escpos".into(),
            x: 10,
            y: 50,
            cell_width: 4,
            level: QrLevel::M,
            rotation: TscRotation::Deg0,
        },
        LabelElement::Barcode {
            data: "SKU-001".into(),
            x: 10,
            y: 120,
            format: "128".into(),
            height: 40,
            readable: true,
            rotation: TscRotation::Deg0,
            narrow: 2,
            wide: 2,
        },
        LabelElement::Box {
            x: 5,
            y: 5,
            x2: 300,
            y2: 200,
            thickness: 2,
        },
        LabelElement::Bar {
            x: 10,
            y: 40,
            width: 280,
            height: 2,
        },
        LabelElement::Erase {
            x: 20,
            y: 20,
            width: 10,
            height: 10,
        },
        LabelElement::Reverse {
            x: 10,
            y: 10,
            width: 100,
            height: 24,
        },
    ];

    let bytes = encode_label(&spec).unwrap();
    let expected = concat!(
        "SIZE 40 mm,30 mm\r\n",
        "GAP 2 mm,0 mm\r\n",
        "DENSITY 8\r\n",
        "SPEED 4\r\n",
        "DIRECTION 0\r\n",
        "REFERENCE 0,0\r\n",
        "SET TEAR ON\r\n",
        "CLS\r\n",
        "TEXT 10,10,\"3\",0,1,1,\"Kopi Susu\"\r\n",
        "QRCODE 10,50,M,4,A,0,M2,S7,\"https://github.com/vioku/react-native-escpos\"\r\n",
        "BARCODE 10,120,\"128\",40,1,0,2,2,\"SKU-001\"\r\n",
        "BOX 5,5,300,200,2\r\n",
        "BAR 10,40,280,2\r\n",
        "ERASE 20,20,10,10\r\n",
        "REVERSE 10,10,100,24\r\n",
        "PRINT 1,2\r\n",
    );

    assert_eq!(String::from_utf8(bytes).unwrap(), expected);
}

#[test]
fn golden_tsc_label_with_bitmap_image() {
    let png_bytes = make_solid_png(8, 2, 0, 0, 0);
    let mut spec = LabelSpec::new(LabelPaper::new(40, 30));
    spec.elements.push(LabelElement::Image {
        source: TscImageData::Bytes(png_bytes),
        x: 16,
        y: 24,
        width: 8,
        mode: TscBitmapMode::Overwrite,
    });

    let bytes = encode_label(&spec).unwrap();

    let mut expected = Vec::new();
    expected.extend_from_slice(b"SIZE 40 mm,30 mm\r\n");
    expected.extend_from_slice(b"GAP 2 mm,0 mm\r\n");
    expected.extend_from_slice(b"CLS\r\n");
    expected.extend_from_slice(b"BITMAP 16,24,1,2,0,");
    expected.extend_from_slice(&[0x00, 0x00]); // TSC black = 0
    expected.extend_from_slice(b"\r\n");
    expected.extend_from_slice(b"PRINT 1,1\r\n");

    assert_eq!(bytes, expected);
}

#[test]
fn tsc_sanitizes_quotes_and_newlines_and_validates_inputs() {
    let mut spec = LabelSpec::new(LabelPaper::new(40, 30));
    spec.elements.push(LabelElement::Text {
        text: "Line1\n\"Quoted\"".into(),
        x: 0,
        y: 0,
        font: "3".into(),
        rotation: TscRotation::Deg0,
        x_scale: 1,
        y_scale: 1,
    });
    let rendered = String::from_utf8(encode_label(&spec).unwrap()).unwrap();
    assert!(rendered.contains("TEXT 0,0,\"3\",0,1,1,\"Line1 \\[\"]Quoted\\[\"]\"\r\n"));

    let mut bad = LabelSpec::new(LabelPaper::new(40, 30));
    bad.density = Some(20);
    assert_eq!(
        encode_label(&bad).unwrap_err().code(),
        ErrorCode::InvalidArgument
    );
}
