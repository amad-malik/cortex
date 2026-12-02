#!/usr/bin/env python3
"""Run stdin Python with every urllib opener mapped to local fake responses."""
import io
import os
from pathlib import Path
import sys
import traceback
import urllib.error
import urllib.request

fixture = Path(os.environ["FAKE_STATE_DIR"]) / "fetch-fixtures"
directory = Path(fixture.read_text().strip())


def note(line):
    # a line in the suite's own log (FAKE_LOG, which the no-curl call passes): the REASON a case ends 1 is checked by the test: which handler refused, and no handler let a redirect through
    path = os.environ.get("FAKE_LOG")
    if path:
        with open(path, "a", encoding="ascii") as handle:
            handle.write(line + "\n")


def refused(error, url):
    #: the line names the exception, its message and the two innermost frames, so that only the handler's own policy decision (ValueError from require, called by redirect_request) can match
    frames = [frame.name for frame in traceback.extract_tb(error.__traceback__)]
    note("handler REFUSED %s: %s via %s on %s" % (type(error).__name__, error, ">".join(frames[-2:]), url))


def state(name):
    path = Path(os.environ["FAKE_STATE_DIR"]) / name
    return path.read_text().strip() if path.exists() else "ok"


class FakeResponse(io.BytesIO):
    status = 200

    def __init__(self, data, url):
        super().__init__(data)
        self.url = url

    def geturl(self):
        return self.url


class FakeOpener:
    def __init__(self, handlers):
        self.redirect = next((handler for handler in handlers if isinstance(handler, urllib.request.HTTPRedirectHandler)),
                             urllib.request.HTTPRedirectHandler())

    def open(self, request, timeout=None):
        url = request.full_url if hasattr(request, "full_url") else request
        log = os.environ.get("FAKE_LOG")
        if log:
            with open(log, "a", encoding="ascii") as handle:
                handle.write("urllib <%s>\n" % url)
        # FAKE_HTTP_REDIRECT=1: every request is offered a redirect to http (the EPEL case); =repomd: only the repomd.xml (fetch_repomd has its own handler); =get: only the objects fetched by get()
        # (the signature, the primary). A mode that offers the fault to EVERY request lets the next handler save a weakened one: each handler is isolated by its own mode.
        redirect_mode = os.environ.get("FAKE_HTTP_REDIRECT")
        is_repomd = url.endswith("/repodata/repomd.xml")
        if redirect_mode == "1" or (redirect_mode == "repomd" and is_repomd) or (redirect_mode == "get" and not is_repomd):
            try:
                self.redirect.redirect_request(urllib.request.Request(url), None, 302, "Found", {}, "http://evil.example/metadata")
            except BaseException as error:
                refused(error, url)
                raise
            note("handler RETURNED a request for the redirect to http on " + url)
        if url.startswith("https://mirrors.fedoraproject.org/metalink?"):
            name = "metalink"
        elif url.startswith("https://mirror.example/epel/"):
            suffix = url.removeprefix("https://mirror.example/epel/")
            name = {"repodata/repomd.xml": "repomd", "repodata/repomd.xml.asc": "signature",
                    "repodata/primary.xml.gz": "primary", "Packages/p/podman-compose.rpm": "package"}.get(suffix)
        elif url.startswith(("https://dl.rockylinux.org/pub/rocky/10.2/", "https://dl.rockylinux.org/vault/rocky/10.2/")):
            # L12: the state files rocky-pub and rocky-vault: 404 (pub only), foreign404 (a 404 reached through a redirect to another host), redirect (vault only)
            on_pub = url.startswith("https://dl.rockylinux.org/pub/")
            mode = state("rocky-pub" if on_pub else "rocky-vault")
            if on_pub and mode == "404":
                raise urllib.error.HTTPError(url, 404, "Not Found", {}, None)
            if on_pub and mode in ("foreign404", "chain404", "same404", "same200") and url.endswith("/repodata/repomd.xml"):
                #: a redirect CHAIN on the pub repomd.xml, each hop offered to the handler the installer passed (it must remember every hop that left the named host):
                # foreign404 pub, another host, 404 there; chain404 pub, another host, back to the named host, 404; same404 pub, the named host again, 404; same200 the same, 200
                def hop(source, target):
                    self.redirect.redirect_request(urllib.request.Request(source), None, 302, "Found", {}, target)
                    if log:
                        with open(log, "a", encoding="ascii") as handle:
                            handle.write("urllib <%s>\n" % target)
                mirror = "https://mirror.example/rocky/" + url.removeprefix("https://dl.rockylinux.org/")
                if mode in ("foreign404", "chain404"):
                    hop(url, mirror)
                    if mode == "foreign404":
                        raise urllib.error.HTTPError(mirror, 404, "Not Found", {}, None)
                    hop(mirror, url + "?via=back")
                    raise urllib.error.HTTPError(url + "?via=back", 404, "Not Found", {}, None)
                hop(url, url + "?via=same")
                if mode == "same404":
                    raise urllib.error.HTTPError(url + "?via=same", 404, "Not Found", {}, None)
            if not on_pub and ((mode == "redirect" and url.endswith("/repodata/repomd.xml")) or (mode == "redirect_asc" and url.endswith(".asc"))):
                # the vault answers a redirect (only the repomd.xml, or only the signature, so that each handler is isolated): the handler the installer passed decides (it must refuse on the vault)
                try:
                    self.redirect.redirect_request(urllib.request.Request(url), None, 302, "Found", {}, "https://dl.rockylinux.org/pub/rocky/10.2/BaseOS/x86_64/os/repodata/repomd.xml")
                except BaseException as error:
                    refused(error, url)
                    raise
                note("handler RETURNED a request for the vault redirect on " + url)
            suffix = url.split("/10.2/", 1)[1]
            repo, rest = suffix.split("/x86_64/os/", 1)
            channel = {"BaseOS": "baseos", "AppStream": "appstream", "CRB": "crb", "extras": "extras"}.get(repo)
            item = {"repodata/repomd.xml": "repomd", "repodata/repomd.xml.asc": "signature",
                    "repodata/primary.xml.gz": "primary"}.get(rest)
            name = f"{channel}-{item}" if channel and item else None
        else:
            name = None
        if name is None:
            raise OSError("unexpected fake URL")
        return FakeResponse((directory / name).read_bytes(), url)


urllib.request.build_opener = lambda *args: FakeOpener(args)
sys.argv[0] = "-"
exec(compile(sys.stdin.read(), "<fake-stdin>", "exec"), {"__name__": "__main__"})
