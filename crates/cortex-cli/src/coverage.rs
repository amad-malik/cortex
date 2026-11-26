//! The `x-cli` strings of the pinned S3 twin that no group registers yet.
//! A group removes its string here in the same commit that registers it.
//! `tests/coverage.rs` compares the partition to the pinned twin. Staffing
//! assignments live in the external project staffing record.

/// Public `x-cli` strings; the single upstream staffing suffix is removed.
pub const NOT_YET: &[&str] = &[
    "cortex handoff accept <id>   (v1 form kept as alias: cortex-handoff --return <id> --decision accept; D-3)",
    "cortex handoff cancel <id> --reason <text>",
    "cortex handoff claim <id>",
    "cortex handoff create ...",
    "cortex handoff mine | cortex handoff list",
    "cortex handoff release <id> [--reason <text>]",
    "cortex handoff return <id> ...",
    "cortex handoff rework <id> --notes <text>   (alias: cortex-handoff --return <id> --decision rework)",
    "cortex handoff show <id>",
    "cortex token inspect <id>",
    "cortex token issue|reissue --worker <id>",
    "cortex token list",
    "cortex token revoke <id> --reason <code>",
    "cortex token revoke-self",
    "cortex whoami",
    "cortex log <type> ... | cortex rules set",
    "cortex record invalidate <id> --reason <text> [--undo]   (alias: cortex invalidate)",
    "cortex record show <id>",
    "cortex record supersede <id> --by <id> --reason <text>",
    "cortex rules",
    "cortex search <q> [--type T]... [--limit N] [--since T] [--until T] [--history]   (alias: cortex-search; the v1-only flags --room --hall --graph --no-rerank are accepted, NOT sent, and noted in one stderr line: nix 2)",
    "cortex boot [--budget N] [--format md|json]",
    "cortex projects",
    "cortex roster",
    "cortex team add <name>",
    "cortex worker add <name> --role R --mode M",
    "cortex worker move|promote|demote",
    "cortex worker retire <id> --reason <text>",
];
