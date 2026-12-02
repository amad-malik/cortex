//! IC-9 response-shape cells: committed before implementation, not executed before the maintainer END.
use cortex_http::install_reply::{InvalidReplay, TokenReplay, TokenReply};
use cortex_types::{Secret, TokenId};
use serde_json::{Value, json};

fn id() -> TokenId {
    TokenId::parse("0193e6a0-0000-7000-8000-000000000001").unwrap()
}
fn marker(expiry: Option<&str>) -> TokenReplay {
    TokenReplay::new(id(), expiry).unwrap()
}
fn fixture_secret() -> String {
    // A runtime-made fixture, not a usable credential or persisted test secret.
    format!("not-a-credential-fixture-{}", std::process::id())
}

#[test]
fn ic_9_fresh_token_shape_is_explicit_and_debug_is_redacted() {
    let secret = fixture_secret();
    let reply = TokenReply::fresh(
        marker(Some("2026-11-17T07:00:00.123456Z")),
        Secret::new(&secret),
    );
    assert_eq!(
        serde_json::to_value(&reply).unwrap(),
        json!({
            "token_id": id().to_string(),
            "token_returned": true,
            "token": secret,
            "expires_at": "2026-11-17T07:00:00.123456Z"
        })
    );
    assert!(!format!("{reply:?}").contains(&secret));
    assert!(!format!("{:?}", reply.replay_marker()).contains(&secret));
}

#[test]
fn ic_9_persisted_marker_round_trip_cannot_replay_the_fresh_secret() {
    let secret = fixture_secret();
    let fresh = TokenReply::fresh(marker(Some("2026-11-17T07:00:00Z")), Secret::new(&secret));
    let saved = serde_json::to_vec(fresh.replay_marker()).unwrap();
    assert!(!String::from_utf8(saved.clone()).unwrap().contains(&secret));
    assert_eq!(
        serde_json::from_slice::<Value>(&saved).unwrap(),
        json!({
            "token_id": id().to_string(),
            "token_returned": false,
            "expires_at": "2026-11-17T07:00:00Z"
        })
    );
    drop(fresh);
    let replay = TokenReply::replay(TokenReplay::from_bytes(&saved).unwrap());
    let body = serde_json::to_value(replay).unwrap();
    assert_eq!(body, serde_json::from_slice::<Value>(&saved).unwrap());
    assert!(body.get("token").is_none());
    assert!(body.get("lead_token").is_none());
}

#[test]
fn ic_9_optional_expiry_is_omitted_and_false_never_carries_a_token_field() {
    let replay = TokenReply::replay(marker(None));
    assert_eq!(
        serde_json::to_value(replay).unwrap(),
        json!({"token_id": id().to_string(), "token_returned": false})
    );
    let fresh = TokenReply::fresh(marker(None), Secret::new(fixture_secret()));
    let body = serde_json::to_value(fresh).unwrap();
    assert_eq!(body["token_returned"], true);
    assert!(body["token"].is_string());
    assert!(body.get("expires_at").is_none());
    assert_eq!(body.as_object().unwrap().len(), 3);
}

#[test]
fn ic_9_corrupt_or_secret_bearing_saved_markers_are_refused_without_echo() {
    let good = json!({"token_id": id().to_string(), "token_returned": false});
    let hostile = fixture_secret();
    for (field, value) in [
        ("token", json!(hostile)),
        ("lead_token", json!(hostile)),
        ("unexpected", json!(hostile)),
        ("token_returned", json!(true)),
        ("token_returned", json!(null)),
        ("token_returned", json!("false")),
        ("token_id", json!(hostile)),
        ("expires_at", json!(hostile)),
        ("expires_at", json!(null)),
    ] {
        let mut bad = good.clone();
        bad[field] = value;
        let e = TokenReplay::from_bytes(&serde_json::to_vec(&bad).unwrap()).unwrap_err();
        assert_eq!(e, InvalidReplay);
        assert_eq!(e.to_string(), "invalid installation token replay");
        assert!(!format!("{e:?}").contains(&hostile));
    }
    let repeated = format!(
        "{{\"token_id\":\"{}\",\"token_returned\":false,\"token_returned\":false}}",
        id()
    );
    let sequence = serde_json::to_vec(&json!([id().to_string(), false, null])).unwrap();
    for raw in [
        b"{}".as_slice(),
        b"null".as_slice(),
        b"[]".as_slice(),
        b"{".as_slice(),
        repeated.as_bytes(),
        sequence.as_slice(),
    ] {
        assert_eq!(TokenReplay::from_bytes(raw).unwrap_err(), InvalidReplay);
    }
}

#[test]
fn ic_9_expiry_uses_the_shared_date_time_validator_and_preserves_fractional_text() {
    for bad in [
        "not-a-time",
        "2026-02-30T07:00:00Z",
        "2026-11-17T07:00:00Z\n",
        "2026-11-17T07:00:00Z\0",
    ] {
        assert_eq!(
            TokenReplay::new(id(), Some(bad)).unwrap_err(),
            InvalidReplay
        );
    }
    let expiry = "2026-11-17T07:00:00.123456789+01:00";
    let saved = serde_json::to_vec(&marker(Some(expiry))).unwrap();
    let decoded = TokenReplay::from_bytes(&saved).unwrap();
    assert_eq!(serde_json::to_value(decoded).unwrap()["expires_at"], expiry);
}
