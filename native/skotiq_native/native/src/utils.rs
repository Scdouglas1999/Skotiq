//! Common utilities for native SDK drivers
//!
//! This module provides:
//! - Text from C buffers and SDK-owned strings
//! - Overflow-safe buffer size calculations
//! - A cleanup guard for half-opened devices
//!
//! Note: each vendor SDK's lock lives with its function table
//! (`vendor::sdk_loader::SdkSlot`), not here.

use skotiq_device::DriverError;
use std::ffi::c_char;

/// The text a C API wrote into a fixed-size buffer or struct field: the bytes
/// up to the first NUL, or the whole buffer when it holds none. Invalid UTF-8
/// is replaced rather than rejected.
pub fn c_text(buffer: &[c_char]) -> String {
    let bytes: Vec<u8> = buffer
        .iter()
        .take_while(|&&c| c != 0)
        .map(|&c| c as u8)
        .collect();
    String::from_utf8_lossy(&bytes).into_owned()
}

/// [`c_text`] trimmed; `None` when the buffer holds only blanks.
pub fn c_text_present(buffer: &[c_char]) -> Option<String> {
    present(&c_text(buffer))
}

/// A string an SDK returns by pointer (a version string compiled into the
/// library), trimmed; `None` for a null pointer or a blank string.
///
/// # Safety
/// `ptr` is null or points to a NUL-terminated string that stays valid for
/// the duration of the call.
pub unsafe fn c_static_text(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    // SAFETY: the caller guarantees a live, NUL-terminated string.
    present(&unsafe { std::ffi::CStr::from_ptr(ptr) }.to_string_lossy())
}

fn present(text: &str) -> Option<String> {
    let text = text.trim();
    (!text.is_empty()).then(|| text.to_string())
}

/// Buffer size for image data, computed with checked arithmetic.
///
/// `width * height * bytes_per_pixel` overflows u32 on large images, and a
/// wrapped product allocates an undersized buffer, so overflow is an error
/// rather than a size.
pub fn calculate_buffer_size(
    width: u32,
    height: u32,
    bytes_per_pixel: u32,
) -> Result<usize, DriverError> {
    width
        .checked_mul(height)
        .and_then(|pixels| pixels.checked_mul(bytes_per_pixel))
        .map(|size| size as usize)
        .ok_or_else(|| {
            DriverError::InvalidParameter(format!(
                "Image buffer size overflow: {}x{} with {} bytes/pixel",
                width, height, bytes_per_pixel
            ))
        })
}

/// [`calculate_buffer_size`] for the signed dimensions C APIs report. A
/// non-positive input is rejected before the cast to u32.
pub fn calculate_buffer_size_i32(
    width: i32,
    height: i32,
    bytes_per_pixel: i32,
) -> Result<usize, DriverError> {
    if width <= 0 || height <= 0 || bytes_per_pixel <= 0 {
        return Err(DriverError::InvalidParameter(format!(
            "Invalid image dimensions: width={}, height={}, bytes_per_pixel={}",
            width, height, bytes_per_pixel
        )));
    }

    // Why: all three values are checked `> 0` above, so
    // i32 → u32 is SAFE (positive i32 fits in u32). The cast is essentially
    // a no-op bit-pattern reinterpretation under that precondition.
    calculate_buffer_size(width as u32, height as u32, bytes_per_pixel as u32)
}

/// A guard that ensures cleanup is called if the guarded block fails.
///
/// This is useful for implementing the pattern where we need to close
/// a device handle if subsequent initialization steps fail after opening.
///
/// # Example
/// ```ignore
/// // Open the device
/// sdk.open(device_id);
///
/// // Create guard that will close on drop if not defused
/// let cleanup_guard = CleanupGuard::new(|| {
///     sdk.close(device_id);
/// });
///
/// // Do initialization that might fail
/// sdk.init(device_id)?;
/// sdk.configure(device_id)?;
///
/// // Success! Defuse the guard so it doesn't clean up
/// cleanup_guard.defuse();
/// ```
pub struct CleanupGuard<F: FnOnce()> {
    cleanup: Option<F>,
}

impl<F: FnOnce()> CleanupGuard<F> {
    pub fn new(cleanup: F) -> Self {
        Self {
            cleanup: Some(cleanup),
        }
    }

    /// Defuse the guard, preventing the cleanup function from running.
    /// Call this when the operation succeeds and cleanup is not needed.
    pub fn defuse(mut self) {
        self.cleanup = None;
    }
}

impl<F: FnOnce()> Drop for CleanupGuard<F> {
    fn drop(&mut self) {
        if let Some(cleanup) = self.cleanup.take() {
            cleanup();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_calculate_buffer_size() {
        // Normal case
        assert_eq!(calculate_buffer_size(100, 100, 2).unwrap(), 20000);

        // Large but valid
        assert_eq!(calculate_buffer_size(4656, 3520, 2).unwrap(), 32778240);

        // Zero dimensions
        assert_eq!(calculate_buffer_size(0, 100, 2).unwrap(), 0);

        // Would overflow - this should error
        let result = calculate_buffer_size(u32::MAX, u32::MAX, 2);
        assert!(result.is_err());
    }

    #[test]
    fn test_calculate_buffer_size_i32() {
        // Normal case
        assert_eq!(calculate_buffer_size_i32(100, 100, 2).unwrap(), 20000);

        // Negative width
        assert!(calculate_buffer_size_i32(-100, 100, 2).is_err());

        // Negative height
        assert!(calculate_buffer_size_i32(100, -100, 2).is_err());

        // Zero bytes per pixel
        assert!(calculate_buffer_size_i32(100, 100, 0).is_err());
    }

    fn c(bytes: &[u8]) -> Vec<c_char> {
        bytes.iter().map(|&b| b as c_char).collect()
    }

    #[test]
    fn c_text_stops_at_the_first_nul() {
        assert_eq!(c_text(&c(b"Hello\0World\0")), "Hello");
        assert_eq!(c_text(&c(b"\0junk")), "");
    }

    #[test]
    fn a_full_buffer_without_a_nul_is_read_to_its_end_and_no_further() {
        let full = c(b"ZWO ASI2600MC Pro");
        assert_eq!(c_text(&full), "ZWO ASI2600MC Pro");
        assert_eq!(c_text(&full[..3]), "ZWO");
    }

    #[test]
    fn c_text_keeps_blanks_and_replaces_invalid_utf8() {
        assert_eq!(c_text(&c(b" name \0")), " name ");
        assert_eq!(c_text(&c(b"a\xffb\0")), "a\u{fffd}b");
    }

    #[test]
    fn present_text_is_trimmed_and_blank_is_none() {
        assert_eq!(c_text_present(&c(b"  SN123 \0")), Some("SN123".to_string()));
        assert_eq!(c_text_present(&c(b"   \0x")), None);
    }

    #[test]
    fn static_text_reads_through_the_pointer_to_its_nul() {
        let version = c(b" 1.2.3 \0");
        assert_eq!(
            // SAFETY: `version` is NUL-terminated and outlives the call.
            unsafe { c_static_text(version.as_ptr()) },
            Some("1.2.3".to_string())
        );
        // SAFETY: a null pointer is allowed.
        assert_eq!(unsafe { c_static_text(std::ptr::null()) }, None);
    }

    #[test]
    fn test_cleanup_guard_defuse() {
        use std::sync::atomic::{AtomicBool, Ordering};

        let cleaned_up = AtomicBool::new(false);
        {
            let guard = CleanupGuard::new(|| {
                cleaned_up.store(true, Ordering::SeqCst);
            });
            guard.defuse();
        }
        // Should NOT have cleaned up because we defused
        assert!(!cleaned_up.load(Ordering::SeqCst));
    }

    #[test]
    fn test_cleanup_guard_drops() {
        use std::sync::atomic::{AtomicBool, Ordering};

        let cleaned_up = AtomicBool::new(false);
        {
            let _guard = CleanupGuard::new(|| {
                cleaned_up.store(true, Ordering::SeqCst);
            });
            // guard is dropped here without defuse
        }
        // Should have cleaned up
        assert!(cleaned_up.load(Ordering::SeqCst));
    }
}
