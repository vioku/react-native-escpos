//! ESC/POS command builders and encoders.

pub mod barcode;
pub mod command;
pub mod hardware;
pub mod qr;
pub mod text;

pub use barcode::{BarcodeFormat, BarcodeOptions, HriPosition, barcode};
pub use command::{Align, Font, TextSize, Underline, feed_dots, feed_lines, init, lf};
pub use hardware::{
    CutMode, CutOptions, DrawerOptions, DrawerPin, StatusRequest, beep, cut, drawer, self_test,
    status,
};
pub use qr::{QrLevel, QrMode, QrOptions, qr};
pub use text::{TextOptions, text};
