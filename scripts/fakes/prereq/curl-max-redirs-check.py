#!/usr/bin/env python3
"""L12 F2 (reviewer-b 15b0b5dd): the installer's vault requests for the repomd.xml.asc (and the other vault objects fetched by get()) carry --location with --max-redirs 0 (the repomd.xml itself is fetched one hop at a time with no --location) and the fake curl only ASSUMES that real curl then refuses a redirect (exit 47).
This check shows it ONCE with the real curl against a loopback server that answers a redirect (http is allowed for this one check; the redirect flags are the installer's):
a control without --max-redirs 0 follows the redirect (exit 0 and the target body), the same request with --max-redirs 0 fails with exit 47.
reviewer-a 59b0d106: the same check also shows, with the real curl, what the installer's repomd.xml fetch relies on since it walks the redirects itself: WITHOUT --location a redirect ends with exit 0, the
HTTP status 302 and the absolute redirect URL (a relative Location resolved), a 200 ends with the body, the status and an EMPTY redirect URL, a 404 with an empty body, the status and an empty URL.
And, with --globoff (reviewer-a a9ca8b6a: a redirect URL is chosen by the server and passed as ONE URL), a path with glob syntax is fetched literally as ONE request; a control without --globoff expands it.
Loopback only; no file outside the temporary folder; exit 0 only when all are as they must be."""
import http.server
import shutil
import subprocess
import sys
import threading
import urllib.parse


seen = []


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        seen.append(urllib.parse.unquote(self.path))
        if self.path == "/start":
            self.send_response(302)
            self.send_header("Location", "/target")
            self.send_header("Content-Length", "0")
            self.end_headers()
        elif urllib.parse.unquote(self.path) == "/glob[1-2]":
            body = b"literal\n"
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif self.path == "/missing":
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
        else:
            body = b"target reached\n"
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    def log_message(self, *args):
        pass


curl = shutil.which("curl")
if not curl:
    print("SKIP: no curl on this host")
    sys.exit(0)
server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
url = "http://127.0.0.1:%d/start" % server.server_address[1]
base = [curl, "--disable", "--silent", "--show-error", "--location", "--proto", "=http", "--proto-redir", "=http"]
follow = subprocess.run(base + ["--max-time", "10", "--", url], capture_output=True)
refuse = subprocess.run(base + ["--max-redirs", "0", "--max-time", "10", "--", url], capture_output=True)
port = server.server_address[1]
hop = [curl, "--disable", "--silent", "--show-error", "--proto", "=http", "--max-time", "10", "--write-out", "\n%{http_code}\n%{redirect_url}", "--"]
step = subprocess.run(hop + [url], capture_output=True)
done = subprocess.run(hop + ["http://127.0.0.1:%d/target" % port], capture_output=True)
gone = subprocess.run(hop + ["http://127.0.0.1:%d/missing" % port], capture_output=True)
seen.clear()
literal = subprocess.run([curl, "--disable", "--silent", "--show-error", "--globoff", "--proto", "=http", "--max-time", "10", "--", "http://127.0.0.1:%d/glob[1-2]" % port], capture_output=True)
literal_seen = list(seen)
seen.clear()
expanded = subprocess.run([curl, "--disable", "--silent", "--show-error", "--proto", "=http", "--max-time", "10", "--", "http://127.0.0.1:%d/glob[1-2]" % port], capture_output=True)
server.shutdown()
expanded_seen = list(seen)
# exactly ONE literal request with --globoff; the control without it succeeds (exit 0) and is seen to ask TWO expanded requests
glob_ok = (literal.returncode == 0 and literal.stdout == b"literal\n" and literal_seen == ["/glob[1-2]"]
           and expanded.returncode == 0 and expanded_seen == ["/glob1", "/glob2"])
hops_ok = glob_ok and (step.returncode == 0 and step.stdout == b"\n302\nhttp://127.0.0.1:%d/target" % port and done.returncode == 0 and done.stdout == b"target reached\n\n200\n"
           and gone.returncode == 0 and gone.stdout == b"\n404\n")
ok = follow.returncode == 0 and follow.stdout == b"target reached\n" and refuse.returncode == 47 and hops_ok
print("%s curl --max-redirs 0 against a loopback redirect: control (follows) exit %d body %r, vault form exit %d (want 47); one hop at a time: redirect %r, 200 %r, 404 %r; --globoff literal %r seen %r, control without it exit %d seen %r" % (
    "ok" if ok else "FAIL", follow.returncode, follow.stdout, refuse.returncode, step.stdout, done.stdout, gone.stdout, literal.stdout, literal_seen, expanded.returncode, expanded_seen))
sys.exit(0 if ok else 1)
