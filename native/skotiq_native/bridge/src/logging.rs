//! The native log: INFO+ on the console and DEBUG+ in a daily rolling
//! `skotiq.log.YYYY-MM-DD` in the host's log directory, seven days kept.
//! `RUST_LOG` overrides the console filter.

use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use tracing_subscriber::fmt;
use tracing_subscriber::fmt::MakeWriter;
use tracing_subscriber::layer::SubscriberExt;
use tracing_subscriber::util::SubscriberInitExt;
use tracing_subscriber::{EnvFilter, Layer};

/// `wgpu_core`/`wgpu_hal` log `Device::maintain: waiting for submission index
/// N` at INFO on every frame once the planetarium renderer runs.
const DEFAULT_FILTER: &str = "info,wgpu_core=warn,wgpu_hal=warn,wgpu=warn,naga=warn";

static LOG_DIR: OnceLock<PathBuf> = OnceLock::new();

/// Keeps the file writer's worker alive for the process.
static LOG_GUARD: OnceLock<tracing_appender::non_blocking::WorkerGuard> = OnceLock::new();

fn console_filter() -> EnvFilter {
    EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new(DEFAULT_FILTER))
}

/// The subscriber used when the log directory cannot be created.
fn console_only_subscriber<W>(writer: W) -> impl tracing::Subscriber + Send + Sync
where
    W: for<'w> MakeWriter<'w> + Send + Sync + 'static,
{
    tracing_subscriber::registry().with(
        fmt::layer()
            .with_target(false)
            .with_writer(writer)
            .with_filter(console_filter()),
    )
}

/// Start the process's log, writing files into `log_dir`. Falls back to the
/// console alone when `log_dir` cannot be created.
pub(crate) fn start(log_dir: &Path) {
    if let Err(e) = std::fs::create_dir_all(log_dir) {
        eprintln!("Failed to create log directory: {}", e);
        if console_only_subscriber(std::io::stdout).try_init().is_ok() {
            tracing::info!("Skotiq Native Bridge initialized (console logging only)");
        }
        return;
    }

    let file_appender = tracing_appender::rolling::daily(log_dir, "skotiq.log");
    let (non_blocking, guard) = tracing_appender::non_blocking(file_appender);

    let console_layer = fmt::layer()
        .with_target(false)
        .with_ansi(true)
        .with_filter(console_filter());
    let file_layer = fmt::layer()
        .with_target(true)
        .with_ansi(false)
        .with_writer(non_blocking)
        .with_filter(EnvFilter::new(format!("debug,{DEFAULT_FILTER}")));

    if tracing_subscriber::registry()
        .with(console_layer)
        .with(file_layer)
        .try_init()
        .is_err()
    {
        eprintln!("A log subscriber is already installed; no file log is written");
        return;
    }
    LOG_DIR.set(log_dir.to_path_buf()).ok();
    LOG_GUARD.set(guard).ok();

    tracing::info!("Skotiq Native Bridge initialized with file logging");
    tracing::info!("Log directory: {}", log_dir.display());
    tracing::info!(
        "Times in this log are UTC; the host's UTC offset is {}",
        chrono::Local::now().format("%:z")
    );
    cleanup_old_logs(log_dir, 7);
}

/// The directory the file log is written to, once it started.
pub(crate) fn log_directory() -> Option<String> {
    LOG_DIR.get().map(|p| p.to_string_lossy().to_string())
}

/// Today's log file, once the file log started. The daily appender names
/// its files by the UTC date, so in the evening west of Greenwich the local
/// date names yesterday's file.
pub(crate) fn current_log_file() -> Option<String> {
    LOG_DIR.get().map(|dir| {
        let today = chrono::Utc::now().format("%Y-%m-%d");
        dir.join(format!("skotiq.log.{}", today))
            .to_string_lossy()
            .to_string()
    })
}

/// Clean up old log files, keeping only the most recent N days
fn cleanup_old_logs(log_dir: &Path, keep_days: i64) {
    use chrono::TimeZone;

    let cutoff = chrono::Local::now() - chrono::Duration::days(keep_days);

    let entries = match std::fs::read_dir(log_dir) {
        Ok(entries) => entries,
        Err(e) => {
            tracing::debug!("Cannot read log directory for cleanup: {}", e);
            return;
        }
    };

    for entry in entries.filter_map(|e| e.ok()) {
        let path = entry.path();
        let name = match path.file_name().and_then(|n| n.to_str()) {
            Some(name) => name,
            None => continue,
        };

        // Parse date from filename like "skotiq.log.2024-01-15"
        if !name.starts_with("skotiq.log.") {
            continue;
        }

        let date_str = match name.strip_prefix("skotiq.log.") {
            Some(s) => s,
            None => continue,
        };

        let file_date = match chrono::NaiveDate::parse_from_str(date_str, "%Y-%m-%d") {
            Ok(date) => date,
            Err(_) => continue, // Skip files with invalid date format
        };

        // Safely create datetime - if None, skip this file
        let file_datetime = match file_date.and_hms_opt(0, 0, 0) {
            Some(dt) => dt,
            None => {
                tracing::debug!("Invalid time components for date {}", date_str);
                continue;
            }
        };

        let file_local = match chrono::Local.from_local_datetime(&file_datetime).single() {
            Some(local) => local,
            None => continue, // Ambiguous or invalid local time
        };

        if file_local < cutoff {
            if let Err(e) = std::fs::remove_file(&path) {
                tracing::warn!("Failed to delete old log file {:?}: {}", path, e);
            } else {
                tracing::debug!("Deleted old log file: {:?}", path);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};

    #[derive(Clone, Default)]
    struct Captured(Arc<Mutex<Vec<u8>>>);

    impl std::io::Write for Captured {
        fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
            self.0.lock().unwrap().extend_from_slice(bytes);
            Ok(bytes.len())
        }

        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    /// Without a log directory the console gets the same filter as with one:
    /// the renderer's per-frame wgpu INFO lines stay out.
    #[test]
    fn the_console_only_log_drops_per_frame_wgpu_lines() {
        let captured = Captured::default();
        let writer = captured.clone();
        let subscriber = console_only_subscriber(move || writer.clone());
        tracing::subscriber::with_default(subscriber, || {
            tracing::info!(target: "wgpu_core::device", "waiting for submission index 7");
            tracing::info!("mount connected");
        });
        let text = String::from_utf8(captured.0.lock().unwrap().clone()).unwrap();
        assert!(text.contains("mount connected"), "{text}");
        assert!(!text.contains("submission index"), "{text}");
    }
}
