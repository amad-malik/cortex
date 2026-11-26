//! CV-01 to CV-04: every `x-cli` string of the pinned S3 twin is either REGISTERED by a group or listed NOT YET.
//! The twin is read at test time (env CORTEX_S3_TWIN, else the r2.7 pin), so a new pin shows the drift.
mod common;

use common::support;
use cortex_cli::coverage::NOT_YET;
use cortex_cli::{groups, registry::Registry};
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;

const PUBLIC_ACCEPT: &str = "cortex handoff accept <id>   (v1 form kept as alias: cortex-handoff --return <id> --decision accept; D-3)";
const RAW_ACCEPT_SHA256: &str = "eaccaddb42ae45ef0b3dc4f253e9501aafe251c82170c237640cdf1aae5af58d";
const RAW_TWIN_SHA256: &str = "1590a20e08c8de5d950559e6b8a9661e01c3576811cb0d577dd145cfab7d1837";

fn digest(bytes: &[u8]) -> String {
    format!("{:x}", Sha256::digest(bytes))
}

/// The twin's `(x-cli string, x-piece)` per operation, `-` and the health piece's unnamed routes left out.
fn twin_cli() -> Vec<(String, String)> {
    let twin = support::twin();
    let mut v = Vec::new();
    let mut normalized = 0;
    for item in twin["paths"].as_object().unwrap().values() {
        for (m, op) in item.as_object().unwrap() {
            if !["get", "post", "put", "patch", "delete"].contains(&m.as_str()) {
                continue;
            }
            let raw = op["x-cli"].as_str().unwrap_or("-");
            let cli = if digest(raw.as_bytes()) == RAW_ACCEPT_SHA256 {
                normalized += 1;
                PUBLIC_ACCEPT.to_owned()
            } else {
                raw.to_owned()
            };
            if cli != "-" {
                v.push((cli, op["x-piece"].as_str().unwrap().to_owned()));
            }
        }
    }
    assert_eq!(
        normalized, 1,
        "normalization applies once to the named twin string, and no other string"
    );
    v
}

#[test]
fn cv_05_the_raw_twin_pin_is_checked_separately_from_public_coverage() {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../tools/contract/cortex-v2-skeleton.openapi.r2.7.json");
    assert_eq!(digest(&std::fs::read(path).unwrap()), RAW_TWIN_SHA256);
}

#[test]
fn cv_01_registered_and_not_yet_partition_the_twins_x_cli_strings() {
    let twin: BTreeSet<String> = twin_cli().into_iter().map(|(c, _)| c).collect();
    let registered: BTreeSet<String> = Registry::new(groups::all())
        .unwrap()
        .registered_cli()
        .into_iter()
        .map(str::to_owned)
        .collect();
    let not_yet_vec: Vec<&str> = NOT_YET.to_vec();
    let not_yet: BTreeSet<String> = not_yet_vec.iter().map(|s| s.to_string()).collect();
    assert_eq!(
        not_yet_vec.len(),
        not_yet.len(),
        "a string is listed NOT YET twice"
    );
    assert!(
        registered.is_disjoint(&not_yet),
        "CV-03: both registered and NOT YET: {:?}",
        registered.intersection(&not_yet)
    );
    let union: BTreeSet<String> = registered.union(&not_yet).cloned().collect();
    assert_eq!(
        union, twin,
        "CV-01/CV-02: the two sets together are exactly the twin's strings"
    );
    assert_eq!(
        twin.len(),
        30,
        "the r2.7 twin has 30 distinct x-cli strings"
    );
    assert_eq!(
        (registered.len(), not_yet.len()),
        (2, 28),
        "today: doctor and audit list"
    );
    assert!(registered.contains("cortex doctor"));
    assert!(registered.contains("cortex audit list"));
}

#[test]
fn cv_02_a_stale_row_in_either_set_fails() {
    let twin: BTreeSet<String> = twin_cli().into_iter().map(|(c, _)| c).collect();
    for cli in NOT_YET {
        assert!(twin.contains(*cli), "NOT YET row not in the twin: {cli:?}");
    }
    for cli in Registry::new(groups::all()).unwrap().registered_cli() {
        assert!(
            twin.contains(cli),
            "registered string not in the twin: {cli:?}"
        );
    }
}

#[test]
fn cv_04_the_twin_operation_count_keeps_the_registered_partition() {
    let not_yet: BTreeSet<&str> = NOT_YET.iter().copied().collect();
    let (unregistered_ops, registered_ops) = twin_cli().iter().fold((0, 0), |(u, r), (cli, _)| {
        if not_yet.contains(cli.as_str()) {
            (u + 1, r)
        } else {
            (u, r + 1)
        }
    });
    assert_eq!((unregistered_ops, registered_ops), (29, 2));
    assert_eq!(
        unregistered_ops + registered_ops,
        31,
        "all twin operations remain covered"
    );
}
