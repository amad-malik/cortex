from contextlib import redirect_stderr
from email.message import Message
import http.client
from io import BytesIO, StringIO
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest

from serve import Handler, InstallDouble, ROUTES


class ContractTest(unittest.TestCase):
    def setUp(self):
        self.now = 0
        self.app = InstallDouble(clock=lambda: self.now)
        self.tokens = self.app.seed
        self.sequence = 0
        self.visited = set()

    def request(self, method, path, body=None, *, label="kos", token=None, key=None, headers=None, peer="127.0.0.1"):
        self.sequence += 1
        fields = {
            "authorization": ["Bearer " + (self.tokens[label] if token is None else token)],
            "x-on-behalf-of": ["person:maintainer-c"],
            "x-reason": ["install.interface_probe"],
        }
        if method == "POST":
            fields["idempotency-key"] = [key or f"test-mutation-{self.sequence:08d}"]
        for name, value in (headers or {}).items():
            if value is None:
                fields.pop(name, None)
            else:
                fields[name] = [value]
        response = self.app.request(method, path, fields, b"" if body is None else json.dumps(body).encode(), peer)
        if response.status < 300:
            self.visited.add((method, path))
        return response

    def create(self, name="kos", **kwargs):
        return self.request("POST", "/v2/install/projects", {"name": name, "lead": {"name": "lead"}}, **kwargs)

    def test_all_install_operations_and_readiness_with_token_replay(self):
        self.assertEqual(self.request("GET", "/v2/install/interface").body["versions"], ["1.0"])
        self.assertEqual(self.request("GET", "/v2/health/ready").status, 200)
        self.assertEqual(self.request("GET", "/v2/install/projects").body, [])

        key = "create-project-same-key"
        created = self.create(key=key)
        self.assertEqual(created.status, 201)
        self.assertTrue(created.body["token_returned"])
        self.assertTrue(created.no_store)
        replay = self.create(key=key)
        self.assertEqual(replay.status, 200)
        self.assertFalse(replay.body["token_returned"])
        self.assertNotIn("lead_token", replay.body)
        self.assertEqual(self.create("different", key=key).body["code"], "idempotency_conflict")
        project = "/v2/install/projects/" + created.body["project"]["id"]
        self.assertEqual(self.request("GET", project).body["name"], "kos")
        self.assertEqual(self.request("POST", project + "/rename", {"name": "renamed"}).body["name"], "renamed")
        self.assertEqual(self.request("POST", project + "/update", {"description": "fixture"}).body["description"], "fixture")
        self.assertEqual(len(self.request("GET", project + "/workers").body), 1)

        worker = self.request("POST", project + "/workers", {"name": "worker"})
        self.assertEqual(worker.status, 201)
        worker_path = "/v2/install/workers/" + worker.body["worker"]["id"]
        self.assertEqual(self.request("POST", worker_path + "/rename", {"name": "member"}).body["name"], "member")
        self.assertEqual(self.request("POST", worker_path + "/update", {"job_roles": ["reader"]}).body["job_roles"], ["reader"])
        self.assertTrue(self.request("POST", worker_path + "/tokens/rotate").body["token_returned"])
        self.assertEqual(self.request("POST", worker_path + "/tokens/revoke").status, 204)
        self.assertEqual(self.request("POST", worker_path + "/retire").body["status"], "retired")

        console = project + "/kos-console-token"
        self.assertEqual(self.request("POST", console + "/rotate").body["code"], "console_token_not_issued")
        self.assertEqual(self.request("POST", console).status, 201)
        self.assertEqual(self.request("POST", console).body["code"], "console_token_exists")
        self.assertEqual(self.request("POST", console + "/rotate").status, 200)
        self.assertEqual(self.request("POST", console + "/revoke").status, 204)
        self.assertEqual(self.request("POST", project + "/retire").body["status"], "retired")

        rotated = self.request("POST", "/v2/install/self/rotate")
        self.assertTrue(rotated.body["token_returned"])
        self.assertEqual(self.request("POST", "/v2/install/self/revoke", token=rotated.body["token"]).status, 204)
        self.assertEqual(len(ROUTES), 20)
        self.assertEqual(sum(route.pattern.startswith("/v2/install/") for _, route, _ in ROUTES), 19)
        for method, route, _ in ROUTES:
            self.assertTrue(any(method == observed and route.fullmatch(path) for observed, path in self.visited), (method, route))

    def test_console_token_issue_lost_reply_recovers_by_rotation(self):
        project = self.create().body["project"]
        path = "/v2/install/projects/" + project["id"] + "/kos-console-token"
        issue_key = "console-issue-lost-reply"
        issue_reason = {"x-reason": "install.issue_console_token"}

        issued = self.request("POST", path, key=issue_key, headers=issue_reason)
        self.assertEqual(issued.status, 201)
        self.assertTrue(issued.body["token_returned"])

        replayed = self.request("POST", path, key=issue_key, headers=issue_reason)
        self.assertEqual(replayed.status, 200)
        self.assertEqual(replayed.body, {"token_id": issued.body["token_id"], "token_returned": False})

        duplicate = self.request("POST", path, key="console-issue-fresh-key", headers=issue_reason)
        self.assertEqual(duplicate.status, 409)
        self.assertEqual(duplicate.body["code"], "console_token_exists")

        rotated = self.request(
            "POST", path + "/rotate", key="console-rotate-fresh-key",
            headers={"x-reason": "install.recover_console_token"},
        )
        self.assertEqual(rotated.status, 200)
        self.assertTrue(rotated.body["token_returned"])
        self.assertNotEqual(rotated.body["token_id"], issued.body["token_id"])
        self.assertNotEqual(rotated.body["token"], issued.body["token"])
        self.assertEqual(self.app.console[project["id"]], rotated.body["token"])

    def test_target_isolation_and_fixed_refusals(self):
        project = self.create("nuvo", label="nuvo").body["project"]
        path = "/v2/install/projects/" + project["id"]
        foreign = self.request("GET", path)
        missing = self.request("GET", "/v2/install/projects/unknown")
        self.assertEqual(foreign, missing)
        self.assertEqual(foreign.body["code"], "not_found")
        self.assertEqual(self.request("GET", "/v2/install/projects").body, [])
        self.assertEqual(self.create("nuvo").body["code"], "name_taken")
        self.assertEqual(self.request("GET", path, headers={"x-on-behalf-of": None}).body["code"], "actor_or_reason_missing")
        self.assertEqual(self.request("GET", path, headers={"x-reason": "install.unlisted"}).body["code"], "reason_not_allowed")
        self.assertEqual(self.request("GET", path, headers={"x-reason": "install.read_project: " + "A" * 32}).body["code"], "validation_failed")
        self.assertEqual(self.request("POST", path + "/retire", headers={"idempotency-key": None}).body["code"], "idempotency_key_required")
        self.assertEqual(self.create("INVALID").body["code"], "validation_failed")
        self.assertEqual(self.request("GET", path, peer="192.0.2.1").status, 401)
        self.assertEqual(self.request("GET", path, token=self.app.seed_worker).status, 403)
        self.assertNotIn(self.tokens["kos"], repr(self.app.audit))

    def test_self_rotate_lost_reply_first_use_and_expiry(self):
        path = "/v2/install/self/rotate"
        first = self.request("POST", path, key="rotate-first-key-123")
        replay = self.request("POST", path, key="rotate-first-key-123")
        self.assertEqual(replay.body, {"token_id": first.body["token_id"], "token_returned": False})
        retry = self.request("POST", path, key="rotate-second-key-123")
        self.assertEqual(self.request("GET", "/v2/install/interface", token=first.body["token"]).status, 401)
        self.assertEqual(self.request("GET", "/v2/install/interface", token=retry.body["token"]).status, 200)
        self.assertEqual(self.request("GET", "/v2/install/interface").status, 401)
        recent = self.request("POST", path, token=retry.body["token"])
        self.now = 900
        self.assertEqual(self.request("GET", "/v2/install/interface", token=retry.body["token"]).status, 401)
        self.assertEqual(self.request("GET", "/v2/install/interface", token=recent.body["token"]).status, 200)

    def test_authentication_limiter_never_rate_limits_a_valid_token(self):
        for attempt in range(11):
            response = self.request("GET", "/v2/install/interface", token="invalid")
            self.assertEqual(response.status, 401 if attempt < 10 else 429)
        self.assertEqual(self.request("GET", "/v2/install/interface").status, 200)
        self.now = 60
        self.assertEqual(self.request("GET", "/v2/install/interface", token="invalid").status, 401)


    def test_project_rename_preserves_the_first_name_for_its_owner(self):
        original = self.create("original").body["project"]
        path = "/v2/install/projects/" + original["id"]
        self.assertEqual(self.request("POST", path + "/rename", {"name": "changed"}).status, 200)
        self.assertEqual(self.create("original", label="nuvo").status, 409)
        other = self.create("other").body["project"]
        other_path = "/v2/install/projects/" + other["id"]
        self.assertEqual(self.request("POST", other_path + "/rename", {"name": "original"}).status, 409)
        self.assertEqual(self.request("POST", path + "/rename", {"name": "original"}).body["id"], original["id"])

    def test_rotation_by_previous_credential_alerts_health_and_log(self):
        path = "/v2/install/self/rotate"
        output = StringIO()
        with redirect_stderr(output):
            self.assertEqual(self.request("POST", path).status, 200)
            self.assertEqual(self.request("POST", path).status, 200)
        self.assertEqual(output.getvalue().splitlines(), ["installation_credential_rotated_with_overlap_old"])
        health = self.app.request("GET", "/v2/health/ready", {}, b"", "127.0.0.1")
        self.assertIn("installation_credential_rotated_with_overlap_old", health.body.get("alerts", []))

    def test_job_roles_use_eight_distinct_names_in_both_mutations(self):
        project = self.create().body["project"]
        workers = f"/v2/install/projects/{project['id']}/workers"
        roles = [f"role-{index}" for index in range(8)]
        created = self.request("POST", workers, {"name": "worker", "job_roles": roles})
        self.assertEqual(created.body["worker"]["job_roles"], roles)
        update = "/v2/install/workers/" + created.body["worker"]["id"] + "/update"
        for index, bad in enumerate([roles + ["ninth"], ["same", "same"], ["Upper"], ["a" * 33]]):
            with self.subTest(operation="create", roles=bad):
                self.assertEqual(self.request("POST", workers, {"name": f"bad-{index}", "job_roles": bad}).status, 422)
            with self.subTest(operation="update", roles=bad):
                self.assertEqual(self.request("POST", update, {"job_roles": bad}).status, 422)
        self.assertEqual(self.request("POST", update, {"job_roles": roles}).body["job_roles"], roles)

    def test_dispatch_refuses_an_incomplete_body_before_routing(self):
        headers = Message()
        headers["Content-Length"] = "3"
        headers["Authorization"] = "Bearer " + self.tokens["kos"]
        headers["X-On-Behalf-Of"] = "person:maintainer-c"
        headers["X-Reason"] = "install.custody_rotate"
        headers["Idempotency-Key"] = "short-frame-unit-0001"
        replies = []
        fixture = SimpleNamespace(
            headers=headers, rfile=BytesIO(b"{}"), server=SimpleNamespace(app=self.app),
            command="POST", path="/v2/install/self/rotate", client_address=("127.0.0.1", 0),
            send_reply=replies.append,
        )
        Handler.dispatch(fixture)
        self.assertEqual([reply.status for reply in replies], [422])
        self.assertEqual(self.app.credentials["kos"].current, self.tokens["kos"])
        self.assertEqual(len(self.app.audit), 0)

    def test_audit_keeps_only_validated_reason_text(self):
        path = "/v2/install/projects"
        self.assertEqual(self.request("GET", path, headers={"x-reason": "install.read_project: inspect registry"}).status, 200)
        self.assertEqual(self.app.audit[-1].get("reason_text"), "inspect registry")
        rejected = self.request("GET", path, headers={"x-reason": "install.read_project: " + "A" * 32})
        self.assertEqual(rejected.status, 422)
        self.assertEqual(rejected.body["code"], "validation_failed")
        self.assertEqual(self.app.audit[-1]["outcome"], "validation_failed")
        self.assertIsNone(self.app.audit[-1].get("reason_text"))

    def test_loopback_executable_writes_private_fixtures_and_serves_json(self):
        with tempfile.TemporaryDirectory() as credentials:
            script = Path(__file__).with_name("serve.py")
            process = subprocess.Popen(
                [sys.executable, "-B", str(script), "--credential-dir", credentials, "--port", "0"],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            try:
                endpoint = process.stdout.readline().strip()
                self.assertTrue(endpoint.startswith("http://127.0.0.1:"))
                token_file = Path(credentials) / "installation.kos.token"
                self.assertEqual(token_file.stat().st_mode & 0o777, 0o600)
                connection = http.client.HTTPConnection("127.0.0.1", int(endpoint.rsplit(":", 1)[1]), timeout=3)
                headers = {
                    "Authorization": "Bearer " + token_file.read_text(),
                    "X-On-Behalf-Of": "person:maintainer-c",
                    "X-Reason": "install.interface_probe",
                }
                connection.request("GET", "/v2/install/interface", headers=headers)
                response = connection.getresponse()
                self.assertEqual(response.status, 200)
                self.assertEqual(json.load(response)["cortex_version"], "0.2.3")

                mutation_headers = {
                    **headers,
                    "Idempotency-Key": "loopback-create-0001",
                    "X-Reason": "install.create_project",
                    "Content-Type": "application/json",
                }
                body = json.dumps({"name": "fixture", "lead": {"name": "lead"}})
                connection.request("POST", "/v2/install/projects", body, mutation_headers)
                response = connection.getresponse()
                self.assertEqual(response.status, 201)
                self.assertEqual(response.getheader("Cache-Control"), "no-store")
                created = json.load(response)
                self.assertTrue(created["token_returned"])

                connection.request("POST", "/v2/install/projects", body, mutation_headers)
                response = connection.getresponse()
                self.assertEqual(response.status, 200)
                self.assertEqual(response.getheader("Cortex-Idempotent-Replay"), "true")
                replay = json.load(response)
                self.assertEqual(replay["project"], created["project"])
                self.assertFalse(replay["token_returned"])
                self.assertNotIn("lead_token", replay)

                connection.request("GET", "/v2/install/interface", headers={**headers, "Authorization": "Bearer invalid"})
                response = connection.getresponse()
                self.assertEqual(response.status, 401)
                self.assertEqual(response.getheader("Content-Type"), "application/problem+json")
                self.assertEqual(json.load(response)["type"], "urn:cortex:problem:token_invalid")
                connection.close()
            finally:
                process.terminate()
                stdout, stderr = process.communicate(timeout=5)
                self.assertEqual(stdout, "")
                self.assertEqual(stderr, "")


if __name__ == "__main__":
    unittest.main()
