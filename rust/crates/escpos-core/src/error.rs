//! Structured error types for `escpos-core`.

use std::fmt;

/// Stable error code category mapped cleanly across the FFI / JS boundary.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(u32)]
pub enum ErrorCode {
    /// One or more input arguments were invalid or out of range.
    InvalidArgument = 1,
    /// The requested character encoding is not supported or failed.
    UnsupportedEncoding = 2,
    /// Image decoding or processing failed.
    InvalidImage = 3,
    /// QR code or barcode data could not be encoded.
    EncodingFailed = 4,
}

/// Error returned by `escpos-core` builders and encoders.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Error {
    code: ErrorCode,
    message: String,
}

impl Error {
    /// Creates a new error with the given code and human-readable message.
    #[must_use]
    pub fn new(code: ErrorCode, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }

    /// Creates an [`ErrorCode::InvalidArgument`] error.
    #[must_use]
    pub fn invalid_argument(message: impl Into<String>) -> Self {
        Self::new(ErrorCode::InvalidArgument, message)
    }

    /// Creates an [`ErrorCode::UnsupportedEncoding`] error.
    #[must_use]
    pub fn unsupported_encoding(message: impl Into<String>) -> Self {
        Self::new(ErrorCode::UnsupportedEncoding, message)
    }

    /// Creates an [`ErrorCode::InvalidImage`] error.
    #[must_use]
    pub fn invalid_image(message: impl Into<String>) -> Self {
        Self::new(ErrorCode::InvalidImage, message)
    }

    /// Creates an [`ErrorCode::EncodingFailed`] error.
    #[must_use]
    pub fn encoding_failed(message: impl Into<String>) -> Self {
        Self::new(ErrorCode::EncodingFailed, message)
    }

    /// Returns the stable error code.
    #[must_use]
    pub const fn code(&self) -> ErrorCode {
        self.code
    }

    /// Returns the error description.
    #[must_use]
    pub fn message(&self) -> &str {
        &self.message
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.message)
    }
}

impl std::error::Error for Error {}

/// Convenience result alias for `escpos-core`.
pub type Result<T> = std::result::Result<T, Error>;
