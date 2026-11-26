# H6 installation API test double

Run the fake in a private test environment. It listens on IPv4 loopback,
writes two synthetic installation credentials into a new private directory,
and prints its base URL. Python 3.10 or later is sufficient.

```sh
credentials=$(mktemp -d)
python3 -B crates/cortex-testkit/fixtures/install_double/serve.py \
  --port 0 --credential-dir "$credentials"
```

Use the printed URL and the `installation.kos.token` file in the consumer
test. Use `installation.nuvo.token` to exercise label isolation. The server
binds port 8601 by default. Stop it with Ctrl-C and discard the fixture
directory when finished.

The fake serves all 19 r9 installation operations plus readiness. It models
registry mutations, attributed requests, target isolation, bounded failed-auth
counting, token-once replies, idempotent replays, and credential rotation and
revocation. State and its test-visible audit trail live in memory. Every
credential it produces is deterministic and synthetic. Start a new process
for a clean fixture. This tool is for consumer tests, and release packages
do not start or depend on it.

`contract-r9.json` records the pinned r9 source hash and copies its HTTP route
inventory and request schemas. The fixture also applies W1-317 for the installer reason
key and maintainer-a ruling 17240afb for job-role limits. The tests use an injected clock for the overlap deadline.

If a KOS console token issue reply is lost, retry with the same key to get `200` without the token.
A fresh issue key gets `409 console_token_exists`. Recover with `/rotate`, a fresh key, and reason `install.recover_console_token`.

r9 lists `204` for console token revoke and leaves the never-issued and retired-project cases unspecified.
The double returns `204` in both cases for an owned project. Consumers should treat this as fixture behavior.

```sh
python3 -B -m unittest discover -s crates/cortex-testkit/fixtures/install_double -v
```
