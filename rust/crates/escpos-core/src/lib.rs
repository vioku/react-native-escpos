#![forbid(unsafe_code)]

//! Core ESC/POS and TSC thermal printer command encoder.
//!
//! This crate contains pure, platform-independent Rust logic with no FFI or
//! platform dependencies so it can be thoroughly tested with `cargo test`.

use std::ffi::CStr;

pub mod encoding;
pub mod error;
pub mod escpos;
pub mod image;
pub mod layout;
pub mod paper;
pub mod tsc;

pub use encoding::Encoding;
pub use error::{Error, ErrorCode, Result};
pub use paper::PaperConfig;

/// Null-terminated crate version string for FFI consumers.
pub const VERSION_CSTR: &CStr =
    match CStr::from_bytes_with_nul(concat!(env!("CARGO_PKG_VERSION"), "\0").as_bytes()) {
        Ok(s) => s,
        Err(_) => panic!("CARGO_PKG_VERSION contains interior NUL byte"),
    };

/// Returns the crate version string.
#[must_use]
pub const fn version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_is_non_empty() {
        assert_ne!(version(), "");
    }
}
