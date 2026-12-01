//! How this process was launched, read from the argv and environment it
//! shares with the Dart entry point. The rules match
//! `apps/desktop/lib/launch_arguments.dart`.

/// True when the process runs as the headless host: the `--headless`
/// argument, or `SKOTIQ_HEADLESS` set to `1`.
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) fn headless_requested<I>(args: I, env_value: Option<&str>) -> bool
where
    I: IntoIterator,
    I::Item: AsRef<str>,
{
    args.into_iter().any(|a| a.as_ref() == "--headless") || env_value == Some("1")
}

/// [`headless_requested`] for this process.
#[cfg(windows)]
pub(crate) fn process_is_headless() -> bool {
    headless_requested(
        std::env::args(),
        std::env::var("SKOTIQ_HEADLESS").ok().as_deref(),
    )
}

#[cfg(test)]
mod tests {
    use super::headless_requested;

    #[test]
    fn the_headless_argument_or_variable_makes_the_process_headless() {
        assert!(headless_requested(["skotiq", "--headless"], None));
        assert!(headless_requested(["skotiq"], Some("1")));
        assert!(!headless_requested(["skotiq"], None));
        assert!(!headless_requested(["skotiq"], Some("0")));
        assert!(!headless_requested(["skotiq", "--headless=1"], None));
    }
}
