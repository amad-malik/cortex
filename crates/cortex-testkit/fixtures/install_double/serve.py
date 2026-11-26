"""H6 loopback test double for the KOS installation interface."""
import argparse
import base64
from collections import OrderedDict, deque
from copy import deepcopy
from dataclasses import dataclass
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, HTTPServer
from ipaddress import ip_address
import json
import os
from pathlib import Path
import re
import stat
import sys
from time import monotonic
from urllib.parse import urlsplit


CONTRACT = json.loads(Path(__file__).with_name("contract-r9.json").read_text())
PLATFORM_ROUTES = "/v2/install"
READY = "/v2/health/ready"
OVERLAP_ROTATION_ALERT = "installation_credential_rotated_with_overlap_old"
LIMIT = 65_536
UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}")
ACTOR = re.compile(r"(?:ai_worker:[A-Za-z0-9_-]{1,64};)?person:[A-Za-z0-9_-]{1,64}")
REASON = re.compile(r"((?:install|update|uninstall)\.[a-z_]{1,48})(?:: ([ -~]{1,200}))?")
SECRET_TEXT = re.compile(r"[A-Za-z0-9+/=]{32}|[A-Za-z0-9_=-]{32}|[0-9a-fA-F]{32}")
STATUSES = {
    "actor_or_reason_missing": 400, "token_invalid": 401, "missing_scope": 403,
    "not_found": 404, "name_taken": 409, "idempotency_conflict": 409,
    "console_token_exists": 409, "console_token_not_issued": 409,
    "validation_failed": 422, "reason_not_allowed": 422,
    "idempotency_key_required": 428, "too_many_failed_authentications": 429,
}


ROUTES = []
for operation, body_schema in CONTRACT["routes"].items():
    method, template = operation.split()
    pattern = re.escape(template)
    for name in ("project_id", "worker_id"):
        pattern = pattern.replace(re.escape("{" + name + "}"), f"(?P<{name}>[^/]+)")
    ROUTES.append((method, re.compile(pattern), (template, body_schema)))


@dataclass(frozen=True)
class Reply:
    status: int
    body: object = None
    no_store: bool = False
    replayed: bool = False


class Refusal(Exception):
    pass


def problem(code):
    status = STATUSES[code]
    return Reply(status, {
        "type": "urn:cortex:problem:" + code, "title": code.replace("_", " "),
        "status": status, "code": code,
    })


def stable_json(value):
    return json.dumps(value, ensure_ascii=True, separators=(",", ":"), sort_keys=True, allow_nan=False)


def unique_object(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("duplicate JSON field")
    return fields


def validate(value, schema):
    if ref := schema.get("$ref"):
        validate(value, CONTRACT["inputs"][ref.rsplit("/", 1)[1]])
        return
    kind = schema["type"]
    if kind == "object" and type(value) is dict:
        properties = schema.get("properties", {})
        if not set(schema.get("required", ())) <= value.keys() <= properties.keys():
            raise Refusal("validation_failed")
        for key, item in value.items():
            validate(item, properties[key])
            if key == "turnkey.repo":
                parsed = urlsplit(item)
                if parsed.scheme != "https" or not parsed.hostname or parsed.username is not None:
                    raise Refusal("validation_failed")
    elif kind == "array" and type(value) is list and len(value) <= schema.get("maxItems", LIMIT):
        for item in value:
            validate(item, schema["items"])
        if schema.get("uniqueItems") and len({stable_json(item) for item in value}) != len(value):
            raise Refusal("validation_failed")
    elif kind == "string" and type(value) is str:
        if (
            len(value) > schema.get("maxLength", LIMIT)
            or ("pattern" in schema and not re.fullmatch(schema["pattern"], value))
            or ("enum" in schema and value not in schema["enum"])
            or (schema.get("format") == "uuid" and not UUID.fullmatch(value))
        ):
            raise Refusal("validation_failed")
    else:
        raise Refusal("validation_failed")


def read_body(raw, schema):
    if schema is None and not raw:
        return {}
    if len(raw) > LIMIT:
        raise Refusal("validation_failed")
    try:
        value = json.loads(raw, object_pairs_hook=unique_object)
        if schema is None:
            if type(value) is not dict or value:
                raise Refusal("validation_failed")
        else:
            validate(value, CONTRACT["inputs"][schema])
    except (ValueError, RecursionError):
        raise Refusal("validation_failed") from None
    return value


@dataclass
class Credential:
    current: str
    previous: str | None = None
    deadline: float = 0.0


class InstallDouble:
    """Single-process, in-memory registry. Integers and the clock make tests repeatable."""

    def __init__(self, clock=monotonic):
        self.clock = clock
        self.sequence = 0
        self.credentials = {label: Credential(self.mint()["token"]) for label in ("kos", "nuvo")}
        self.seed = {label: entry.current for label, entry in self.credentials.items()}
        self.seed_worker = self.mint()["token"]
        self.projects = {}
        self.project_names = {}
        self.workers = {}
        self.owners = {}
        self.console = {}
        self.worker_tokens = {}
        self.replays = {}
        self.failed = OrderedDict()
        self.audit = deque(maxlen=4096)
        self.alerts = set()

    def identifier(self):
        self.sequence += 1
        return f"018f0000-0000-7000-8000-{self.sequence:012x}"

    def mint(self):
        identifier = self.identifier()
        secret = base64.urlsafe_b64encode(sha256(("H6 synthetic fixture " + identifier).encode()).digest())
        token = "ctx2_" + identifier.replace("-", "") + "." + secret.decode().rstrip("=")
        return {"token_id": identifier, "token": token, "token_returned": True}

    def authenticate(self, token, peer):
        if ip_address(peer).is_loopback:
            for label, credential in self.credentials.items():
                if token and token == credential.current:
                    credential.previous = None
                    return label, False
                if token and token == credential.previous and self.clock() < credential.deadline:
                    return label, True
            if token and (token == self.seed_worker or token in self.worker_tokens.values() or token in self.console.values()):
                raise Refusal("missing_scope")

        key = (peer, sha256(token.encode()).digest()[:8])
        now = self.clock()
        count, cutoff = self.failed.pop(key, (0, now + 60))
        if now >= cutoff:
            count, cutoff = 0, now + 60
        if count == 10:
            cutoff = now + 60
        self.failed[key] = (count + 1, cutoff)
        if len(self.failed) > 4096:
            self.failed.popitem(last=False)
        raise Refusal("too_many_failed_authentications" if count >= 10 else "token_invalid")

    @staticmethod
    def header(headers, name):
        values = headers.get(name, ())
        return values[0] if len(values) == 1 else ""

    def request(self, method, path, headers, raw, peer):
        route = next(((m.fullmatch(path), data) for verb, m, data in ROUTES if verb == method and m.fullmatch(path)), None)
        if route is None:
            return problem("not_found")
        match, (template, schema) = route
        authorization = self.header(headers, "authorization")
        if template == READY and "authorization" not in headers:
            return self.readiness()
        label, actor, reason, reason_text, overlap = None, None, None, None, False
        target = next(iter(match.groupdict().values()), None)
        try:
            label, overlap = self.authenticate(authorization.removeprefix("Bearer ") if authorization.startswith("Bearer ") else "", peer)
            value = self.header(headers, "x-on-behalf-of")
            if not ACTOR.fullmatch(value):
                raise Refusal("actor_or_reason_missing")
            actor = value
            reason_match = REASON.fullmatch(self.header(headers, "x-reason"))
            if not reason_match:
                raise Refusal("actor_or_reason_missing")
            key, text = reason_match.groups()
            if key not in CONTRACT["reason_keys"]:
                raise Refusal("reason_not_allowed")
            if text and SECRET_TEXT.search(text):
                raise Refusal("validation_failed")
            reason, reason_text = key, text
            key = self.header(headers, "idempotency-key")
            if method == "POST" and not re.fullmatch(r"[!-~]{16,128}", key):
                raise Refusal("idempotency_key_required")
            body = read_body(raw, schema)
            args = match.groupdict()
            project_id = args.get("project_id")
            worker_id = args.get("worker_id")
            worker = self.workers.get(worker_id) if worker_id else None
            if worker_id and worker is None:
                raise Refusal("not_found")
            if worker is not None:
                project_id = worker["project_id"]
            if project_id and self.owners.get(project_id) != label:
                raise Refusal("not_found")
            project = self.projects.get(project_id)
            if method == "POST":
                response = self.mutate(label, overlap, key, template, path, body, project, worker)
            else:
                response = self.read(label, template, project)
            outcome = "allowed"
        except Refusal as error:
            outcome = error.args[0]
            response = problem(outcome)
        # A burst of already limited attempts cannot grow the audit. No submitted secret or body is recorded.
        if outcome != "too_many_failed_authentications":
            self.audit.append({
                "label": label, "actor": actor, "reason": reason, "reason_text": reason_text,
                "route": f"{method} {template}",
                "target": target if target and UUID.fullmatch(target) else None,
                "outcome": outcome, "overlap_old": overlap,
            })
        return deepcopy(response)

    def readiness(self):
        return Reply(200, {"status": "ready", "alerts": sorted(self.alerts)})

    def read(self, label, template, project):
        if template == READY:
            return self.readiness()
        if template == PLATFORM_ROUTES + "/interface":
            return Reply(200, {"interface": "install", "versions": ["1.0"], "cortex_version": "0.2.3"})
        if template == PLATFORM_ROUTES + "/projects":
            return Reply(200, [p for i, p in self.projects.items() if self.owners[i] == label])
        if template.endswith("/workers"):
            return Reply(200, self.project_workers(project["id"]))
        return Reply(200, project)

    def mutate(self, label, overlap, key, template, path, body, project, worker):
        replay_key = (label, key)
        fingerprint = sha256(stable_json([path, body]).encode()).digest()
        if replay_key in self.replays:
            before, response = self.replays[replay_key]
            if before != fingerprint:
                raise Refusal("idempotency_conflict")
            return response
        response = self.apply(label, overlap, template, body, project, worker)
        saved = deepcopy(response.body)
        if response.no_store:
            saved.pop("token", None)
            saved.pop("lead_token", None)
            saved["token_returned"] = False
        self.replays[replay_key] = (fingerprint, Reply(200 if response.status == 201 else response.status, saved, replayed=True))
        return response

    def apply(self, label, overlap, template, body, project, worker):
        operation = template.removeprefix(PLATFORM_ROUTES)
        if operation.startswith("/self/"):
            credential = self.credentials[label]
            if operation.endswith("/revoke"):
                credential.current = ""
                credential.previous = None
                return Reply(204)
            result = self.mint()
            if overlap:
                self.alerts.add(OVERLAP_ROTATION_ALERT)
                print(OVERLAP_ROTATION_ALERT, file=sys.stderr)
            else:
                credential.previous = credential.current
                credential.deadline = self.clock() + 900
            credential.current = result["token"]
            return Reply(200, result, True)
        if operation == "/projects":
            return self.create_project(label, body)
        if worker is not None:
            return self.change_worker(operation, project, worker, body)
        if "/kos-console-token" in operation:
            return self.change_console(operation, project, body)
        if operation.endswith("/workers"):
            self.require_active(project)
            made, bearer = self.create_worker(project["id"], body, body.get("role", "member"))
            return Reply(201, {"worker": made, "token": bearer, "token_returned": True}, True)
        if operation.endswith("/retire"):
            project["status"] = "retired"
            for member in self.project_workers(project["id"]):
                member["status"] = "retired"
                self.worker_tokens.pop(member["id"], None)
            self.console.pop(project["id"], None)
        else:
            self.require_active(project)
            if operation.endswith("/rename"):
                self.reserve_project_name(body["name"], project["id"])
            project.update(body)
        return Reply(200, project)

    @staticmethod
    def require_active(*rows):
        if any(row["status"] != "active" for row in rows):
            raise Refusal("not_found")

    @staticmethod
    def require_name(name, rows, except_id=None):
        if any(row["name"] == name and row["id"] != except_id for row in rows):
            raise Refusal("name_taken")

    def project_workers(self, project_id):
        return [worker for worker in self.workers.values() if worker["project_id"] == project_id]

    def reserve_project_name(self, name, identifier):
        owner = self.project_names.get(name, identifier)
        if owner != identifier:
            raise Refusal("name_taken")
        self.project_names[name] = identifier

    def create_project(self, label, body):
        identifier = self.identifier()
        self.reserve_project_name(body["name"], identifier)
        lead, bearer = self.create_worker(identifier, body["lead"], "project_lead")
        project = {
            "id": identifier, "name": body["name"],
            "display_name": body.get("display_name", body["name"]),
            "description": body.get("description", ""), "labels": body.get("labels", {}),
            "lead_worker_id": lead["id"], "status": "active",
        }
        self.projects[identifier] = project
        self.owners[identifier] = label
        return Reply(201, {"project": project, "lead": lead, "lead_token": bearer, "token_returned": True}, True)

    def check_worker_references(self, project_id, body):
        # Teams cannot be created on the installation interface.
        if "team_id" in body:
            raise Refusal("not_found")
        if "reports_to" in body:
            manager = self.workers.get(body["reports_to"])
            if not manager or manager["project_id"] != project_id or manager["status"] != "active":
                raise Refusal("not_found")

    def create_worker(self, project_id, body, role):
        self.require_name(body["name"], self.project_workers(project_id))
        self.check_worker_references(project_id, body)
        made = {
            "id": self.identifier(), "project_id": project_id, "name": body["name"],
            "display_name": body.get("display_name", body["name"]), "role": role,
            "team_id": None, "reports_to": body.get("reports_to"), "status": "active",
            "job_roles": body.get("job_roles", []), "mode": body.get("mode", "default"),
            "profile_ref": body.get("profile_ref"),
        }
        self.workers[made["id"]] = made
        bearer = self.mint()["token"]
        self.worker_tokens[made["id"]] = bearer
        return made, bearer

    def change_worker(self, operation, project, worker, body):
        worker_id = worker["id"]
        if operation.endswith("/tokens/revoke"):
            self.worker_tokens.pop(worker_id, None)
            return Reply(204)
        self.require_active(project, worker)
        if operation.endswith("/tokens/rotate"):
            result = self.mint()
            self.worker_tokens[worker_id] = result["token"]
            return Reply(200, result, True)
        if operation.endswith("/retire"):
            if worker["role"] == "project_lead":
                raise Refusal("validation_failed")
            worker["status"] = "retired"
            self.worker_tokens.pop(worker_id, None)
        else:
            if operation.endswith("/rename"):
                self.require_name(body["name"], self.project_workers(project["id"]), worker_id)
            self.check_worker_references(project["id"], body)
            worker.update(body)
        return Reply(200, worker)

    def change_console(self, operation, project, body):
        project_id = project["id"]
        if operation.endswith("/revoke"):
            self.console.pop(project_id, None)
            return Reply(204)
        self.require_active(project)
        rotate = operation.endswith("/rotate")
        if rotate and project_id not in self.console:
            raise Refusal("console_token_not_issued")
        if not rotate and project_id in self.console:
            raise Refusal("console_token_exists")
        result = self.mint()
        self.console[project_id] = result["token"]
        return Reply(200 if rotate else 201, result, True)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def setup(self):
        self.request.settimeout(3)
        super().setup()

    def send_error(self, code, message=None, explain=None):
        self.send_reply(problem("not_found" if code in (404, 501) else "validation_failed"))

    def send_reply(self, reply):
        payload = b"" if reply.body is None else stable_json(reply.body).encode()
        self.send_response(reply.status)
        self.send_header("Content-Length", str(len(payload)))
        if reply.body is not None:
            self.send_header("Content-Type", "application/problem+json" if reply.status >= 400 else "application/json")
        if reply.no_store:
            self.send_header("Cache-Control", "no-store")
        if reply.replayed:
            self.send_header("Cortex-Idempotent-Replay", "true")
        self.end_headers()
        self.wfile.write(payload)

    def dispatch(self):
        headers = {name.lower(): self.headers.get_all(name) for name in self.headers.keys()}
        length = headers.get("content-length", ["0"])
        if "transfer-encoding" in headers or len(length) != 1 or not re.fullmatch("[0-9]{1,6}", length[0]) or int(length[0]) > LIMIT:
            self.send_reply(problem("validation_failed"))
            return
        declared = int(length[0])
        raw = self.rfile.read(declared)
        if len(raw) != declared:
            self.send_reply(problem("validation_failed"))
            return
        self.send_reply(self.server.app.request(self.command, self.path, headers, raw, self.client_address[0]))

    do_GET = dispatch
    do_POST = dispatch


class Server(HTTPServer):
    def handle_error(self, request, client_address):
        # Fixture errors never show raw requests or fixture credential values.
        print("H6 fixture connection failed", file=sys.stderr)


def write_fixture_credentials(path, app):
    directory = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    created = []
    try:
        meta = os.fstat(directory)
        if meta.st_uid != os.geteuid() or stat.S_IMODE(meta.st_mode) != 0o700:
            raise ValueError("fixture credential directory must be owned by the caller and mode 0700")
        for label, token in app.seed.items():
            name = f"installation.{label}.token"
            fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=directory)
            created.append(name)
            with os.fdopen(fd, "w", encoding="ascii") as file:
                os.fchmod(file.fileno(), 0o600)
                file.write(token)
    except (OSError, ValueError):
        for name in created:
            os.unlink(name, dir_fd=directory)
        raise
    finally:
        os.close(directory)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8601, help="loopback port, or 0 for an available port")
    parser.add_argument("--credential-dir", type=Path, required=True, help="empty, private fixture directory (0700)")
    args = parser.parse_args()
    try:
        app = InstallDouble()
        with Server(("127.0.0.1", args.port), Handler) as server:
            server.app = app
            write_fixture_credentials(args.credential_dir, app)
            print(f"http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()
    except (OSError, OverflowError, ValueError):
        parser.exit(1, "H6 fixture setup failed: check the port and private credential directory\n")


if __name__ == "__main__":
    main()
