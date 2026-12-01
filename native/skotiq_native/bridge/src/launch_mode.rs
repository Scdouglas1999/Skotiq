//! How this process was launched, read from the argv and environment it
//! shares with the Dart entry point. The rules match
//! `apps/desktop/lib/launch_arguments.dart`.

/// True when the process runs as the headless host: the `--headless`
/// argument, or `SKOTIQ_HEADLESS` set to `1`, `true` or `yes` (any case,
/// surrounding spaces ignored).
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) fn headless_requested<I>(args: I, env_value: Option<&str>) -> bool
where
    I: IntoIterator,
    I::Item: AsRef<str>,
{
    args.into_iter().any(|a| a.as_ref() == "--headless") || env_flag(env_value)
}

/// `1`, `true` or `yes`, in any case, surrounding spaces ignored.
#[cfg_attr(not(windows), allow(dead_code))]
fn env_flag(value: Option<&str>) -> bool {
    value.is_some_and(|v| {
        let v = v.trim();
        v == "1" || v.eq_ignore_ascii_case("true") || v.eq_ignore_ascii_case("yes")
    })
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

    #[test]
    fn the_variable_takes_every_yes_the_app_takes() {
        for value in ["1", "true", "yes", "TRUE", " Yes "] {
            assert!(headless_requested(["skotiq"], Some(value)), "{value}");
        }
        for value in ["", "0", "false", "no", "on"] {
            assert!(!headless_requested(["skotiq"], Some(value)), "{value}");
        }
    }
}
