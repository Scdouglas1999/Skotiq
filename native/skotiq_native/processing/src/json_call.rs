//! The one shape of a JSON entry point: decode the request, run the work,
//! encode the reply. The bridge answers each [`JsonCallError`] with its own
//! FFI error kind.

use serde::{de::DeserializeOwned, Serialize};
use std::fmt;

/// Why a JSON entry point failed, with the words it answers with.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum JsonCallError {
    /// The request did not decode.
    Args(String),
    /// The work refused or failed, in its own words.
    Failed(String),
    /// The reply did not encode.
    Encode(String),
    /// The operator canceled the work: the encoded canceled outcome
    /// (`{"kind":"cancelled", ...}`) that says where it stopped.
    Cancelled(String),
}

impl fmt::Display for JsonCallError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self)
    }
}

impl std::error::Error for JsonCallError {}

/// The words, which is what each entry point answered with as a `String`.
impl std::ops::Deref for JsonCallError {
    type Target = str;

    fn deref(&self) -> &str {
        match self {
            JsonCallError::Args(m)
            | JsonCallError::Failed(m)
            | JsonCallError::Encode(m)
            | JsonCallError::Cancelled(m) => m,
        }
    }
}

impl PartialEq<str> for JsonCallError {
    fn eq(&self, other: &str) -> bool {
        **self == *other
    }
}

impl PartialEq<&str> for JsonCallError {
    fn eq(&self, other: &&str) -> bool {
        **self == **other
    }
}

impl PartialEq<String> for JsonCallError {
    fn eq(&self, other: &String) -> bool {
        **self == **other
    }
}

impl Serialize for JsonCallError {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(self)
    }
}

/// A failure in the work's own words, or the canceled outcome a stopped
/// render or post-session run returns.
impl From<String> for JsonCallError {
    fn from(message: String) -> Self {
        if is_cancelled_outcome(&message) {
            JsonCallError::Cancelled(message)
        } else {
            JsonCallError::Failed(message)
        }
    }
}

/// Whether `message` is the encoded outcome of canceled work, or the bare
/// discriminator a cancel falls back to when the outcome did not encode.
fn is_cancelled_outcome(message: &str) -> bool {
    use crate::post_session::cancel::CANCELLED_KIND;
    message == CANCELLED_KIND
        || serde_json::from_str::<serde_json::Value>(message)
            .is_ok_and(|outcome| outcome["kind"] == CANCELLED_KIND)
}

/// `json` as the `noun` request.
pub fn decode<A: DeserializeOwned>(noun: &str, json: &str) -> Result<A, JsonCallError> {
    serde_json::from_str(json).map_err(|e| JsonCallError::Args(format!("invalid {noun} args: {e}")))
}

/// `reply` as JSON text.
pub fn encode<R: Serialize + ?Sized>(reply: &R) -> Result<String, JsonCallError> {
    serde_json::to_string(reply)
        .map_err(|e| JsonCallError::Encode(format!("failed to encode result: {e}")))
}

/// `run` on the `noun` request in `json`, its reply as JSON text.
pub fn json_call<A, R>(
    noun: &str,
    json: &str,
    run: impl FnOnce(A) -> Result<R, String>,
) -> Result<String, JsonCallError>
where
    A: DeserializeOwned,
    R: Serialize,
{
    let args = decode(noun, json)?;
    encode(&run(args)?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_failure_keeps_the_words_entry_points_answered_with() {
        let bad = json_call::<u32, u32>("stitch", "\"x\"", Ok).unwrap_err();
        assert!(matches!(&bad, JsonCallError::Args(_)));
        assert!(
            bad.to_string().starts_with("invalid stitch args: "),
            "{bad}"
        );
        let failed = json_call::<u32, u32>("stitch", "3", |_| Err("no panels".into())).unwrap_err();
        assert_eq!(failed, JsonCallError::Failed("no panels".into()));
        assert_eq!(
            json_call::<u32, u32>("stitch", "3", |n| Ok(n + 1)).unwrap(),
            "4"
        );
        let stopped = json_call::<u32, u32>("stitch", "3", |_| {
            Err(r#"{"kind":"cancelled","renderId":"r1","phase":"render"}"#.into())
        })
        .unwrap_err();
        assert!(
            matches!(&stopped, JsonCallError::Cancelled(_)),
            "{stopped:?}"
        );
        let quoted = json_call::<u32, u32>("stitch", "3", |_| {
            Err(r#"bad panel {"kind":"cancelled"}"#.into())
        })
        .unwrap_err();
        assert!(matches!(&quoted, JsonCallError::Failed(_)), "{quoted:?}");
    }
}
