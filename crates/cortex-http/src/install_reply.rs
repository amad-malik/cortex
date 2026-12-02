//! H2 token response and secret-free replay shapes (r9 TokenOnce/TokenReplay).
//! Only `TokenReplay` belongs in an idempotency store. It cannot hold a secret or arbitrary
//! payload, and decoding a saved marker refuses those fields. `TokenReply` is an outgoing
//! response only: its fresh variant owns the zeroising secret until serialization/drop.
//! Store/transaction and live route integration remain separate work.
use cortex_types::{Secret, TokenId};
use serde::ser::SerializeStruct;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct InvalidReplay;
impl fmt::Display for InvalidReplay {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("invalid installation token replay")
    }
}
impl std::error::Error for InvalidReplay {}

/// The marker's flag has exactly one representable value, including after storage decode.
#[derive(Debug, Clone, Copy)]
struct NotReturned;
impl Serialize for NotReturned {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_bool(false)
    }
}
impl<'de> Deserialize<'de> for NotReturned {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        if bool::deserialize(deserializer)? {
            Err(serde::de::Error::custom("a replay cannot return a token"))
        } else {
            Ok(Self)
        }
    }
}

/// Secret-free IDs/expiry only. Fields are private; a caller cannot add a token or change the flag.
#[derive(Debug, Clone, Serialize)]
pub struct TokenReplay {
    token_id: TokenId,
    token_returned: NotReturned,
    #[serde(skip_serializing_if = "Option::is_none")]
    expires_at: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SavedReplay {
    token_id: TokenId,
    token_returned: NotReturned,
    #[serde(default, deserialize_with = "present_expiry")]
    expires_at: Option<String>,
}

// Omission is allowed; an explicitly present null is not a date-time string.
fn present_expiry<'de, D: Deserializer<'de>>(d: D) -> Result<Option<String>, D::Error> {
    String::deserialize(d).map(Some)
}

fn check_expiry(expiry: Option<&str>) -> Result<(), InvalidReplay> {
    if expiry.is_some_and(|text| cortex_types::datetime::validate(text).is_err()) {
        Err(InvalidReplay)
    } else {
        Ok(())
    }
}

impl TokenReplay {
    pub fn new(token_id: TokenId, expires_at: Option<&str>) -> Result<Self, InvalidReplay> {
        check_expiry(expires_at)?;
        Ok(Self {
            token_id,
            token_returned: NotReturned,
            expires_at: expires_at.map(str::to_owned),
        })
    }

    /// Decode an object strictly without returning serde text that might echo stored input.
    pub fn from_bytes(raw: &[u8]) -> Result<Self, InvalidReplay> {
        if raw
            .iter()
            .find(|b| !matches!(**b, b' ' | b'\t' | b'\r' | b'\n'))
            != Some(&b'{')
        {
            return Err(InvalidReplay);
        }
        let saved: SavedReplay =
            cortex_module::strict_from_slice(raw).map_err(|_| InvalidReplay)?;
        check_expiry(saved.expires_at.as_deref())?;
        Ok(Self {
            token_id: saved.token_id,
            token_returned: saved.token_returned,
            expires_at: saved.expires_at,
        })
    }
}

// No Deserialize or Clone on the outgoing fresh response. The store accepts its separate marker.
enum Value {
    Fresh(Secret),
    Replay,
}
pub struct TokenReply {
    replay: TokenReplay,
    value: Value,
}
impl TokenReply {
    pub fn fresh(replay: TokenReplay, token: Secret) -> Self {
        Self {
            replay,
            value: Value::Fresh(token),
        }
    }
    pub fn replay(replay: TokenReplay) -> Self {
        Self {
            replay,
            value: Value::Replay,
        }
    }
    pub fn replay_marker(&self) -> &TokenReplay {
        &self.replay
    }
}
impl fmt::Debug for TokenReply {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("TokenReply(<redacted>)")
    }
}
impl Serialize for TokenReply {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let Value::Fresh(token) = &self.value else {
            return self.replay.serialize(serializer);
        };
        let mut fields = serializer.serialize_struct(
            "TokenOnce",
            3 + usize::from(self.replay.expires_at.is_some()),
        )?;
        fields.serialize_field("token_id", &self.replay.token_id)?;
        fields.serialize_field("token_returned", &true)?;
        // This is the explicit outgoing wire boundary; the marker never receives these bytes.
        fields.serialize_field("token", token.expose())?;
        if let Some(expiry) = &self.replay.expires_at {
            fields.serialize_field("expires_at", expiry)?;
        }
        fields.end()
    }
}
