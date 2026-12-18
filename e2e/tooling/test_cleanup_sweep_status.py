#!/usr/bin/env python3
"""Offline check that cleanup.sh fails on list/parse errors, unexpected list
shapes and partial pages (totalNum above the items returned), and that
CLEANUP_GOLDEN_EXTRA_FQDNS deletes only exact-match routing domains, and that
the name prefix matches only at a "-" boundary (terminate-access records by
accountName). Loopback stub, no tenant."""
import json
import os
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(HERE, "..", "cleanup.sh")
STATE = {"mode": "ok", "deletes": []}
DOMAINS = ["10.60.0.0/24", "10.60.0.0/2", "10.60.1.1-10.60.1.50", "other.example.com",
           "e2e-golden-web.example.com"]


class Stub(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, code, body=b""):
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        self.reply(200, json.dumps({"access_token": "tok"}).encode())

    def do_PUT(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        self.reply(200)

    def do_GET(self):
        ep = self.path.split("?")[0].split("/accessSecurity/", 1)[-1]
        mode = STATE["mode"]
        if ep == "terminateAccess/machine" and mode == "list500":
            return self.reply(500, b"{}")
        if ep == "terminateAccess/machine" and mode == "badjson":
            return self.reply(200, b"<html>")
        if ep == "applications" and mode == "partial":
            # The golden app is on a page that was not returned.
            return self.reply(200, json.dumps({"items": [{"id": "x", "name": "other"}], "totalNum": 2}).encode())
        if ep == "applications" and mode == "shape":
            return self.reply(200, json.dumps({"warnings": [], "applications": [{"id": "g", "name": "e2e-golden-web"}]}).encode())
        if ep == "applications" and mode == "error200":
            return self.reply(200, json.dumps({"error": "internal"}).encode())
        if ep == "terminateAccess/machine" and mode == "ok":
            # Owned record has a display name; a foreign one has a prefixed name.
            items = [{"id": "owned", "accountName": "e2e-golden-machine", "name": "Friendly machine"},
                     {"id": "foreign", "accountName": "someone-else", "name": "e2e-golden-x"}]
            return self.reply(200, json.dumps({"items": items}).encode())
        if ep == "securityGroup" and mode == "ok":
            names = ["e2e-golden", "e2e-golden-web", "e2e-golden2-x", "e2e-goldenTest"]
            return self.reply(200, json.dumps({"items": [{"id": n, "name": n} for n in names]}).encode())
        if ep == "routingDomains":
            if mode == "rd500":
                return self.reply(500, b"{}")
            if mode == "rdpartial":
                return self.reply(200, json.dumps({"items": [], "totalNum": 1}).encode())
            items = [{"fqdn": d, "flag": "disabled"} for d in DOMAINS]
            return self.reply(200, json.dumps({"items": items}).encode())
        self.reply(200, b'{"items": []}')

    def do_DELETE(self):
        STATE["deletes"].append(self.path)
        self.reply(204)


def run(base, mode, extra=""):
    STATE["mode"], STATE["deletes"] = mode, []
    env = {"PATH": os.environ["PATH"], "HOME": tempfile.gettempdir(),
           "CITRIX_CUSTOMER_ID": "c", "CITRIX_CLIENT_ID": "i", "CITRIX_CLIENT_SECRET": "s",
           "SPA_BASE_URL": base + "/accessSecurity", "SPA_TOKEN_URL": base,
           "PREFIX": "e2e-golden", "CLEANUP_GOLDEN_EXTRA_FQDNS": extra}
    return subprocess.run(["bash", SCRIPT], env=env, capture_output=True, text=True, timeout=60)


def main():
    srv = ThreadingHTTPServer(("127.0.0.1", 0), Stub)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    base = "http://127.0.0.1:%d" % srv.server_port
    failures = []
    bad_modes = ("list500", "badjson", "rd500", "partial", "shape", "error200", "rdpartial")
    for mode in bad_modes:
        p = run(base, mode)
        if p.returncode == 0 or "cleanup: done" in p.stdout:
            failures.append("%s: cleanup.sh reported clean (rc=%d)" % (mode, p.returncode))
    p = run(base, "ok", "10.60.0.0/24 10.60.1.1-10.60.1.50")
    got = sorted(d.rsplit("/routingDomains/", 1)[-1] for d in STATE["deletes"] if "/routingDomains/" in d)
    groups = sorted(d.rsplit("/securityGroup/", 1)[-1] for d in STATE["deletes"] if "/securityGroup/" in d)
    if groups != ["e2e-golden", "e2e-golden-web"]:
        failures.append("prefix boundary: deleted security groups %r" % groups)
    machines = [d.rsplit("/terminateAccess/machine/", 1)[-1] for d in STATE["deletes"] if "/terminateAccess/machine/" in d]
    if machines != ["owned"]:
        failures.append("terminate-access match by accountName: deleted %r, want ['owned']" % machines)
    want = sorted(["10.60.0.0%2F24", "10.60.1.1-10.60.1.50", "e2e-golden-web.example.com"])
    if p.returncode != 0 or got != want:
        failures.append("CLEANUP_GOLDEN_EXTRA_FQDNS: rc=%d deletes %r, want %r" % (p.returncode, got, want))
    srv.shutdown()
    if failures:
        for f in failures:
            print("FAIL: " + f)
        sys.exit(1)
    print("PASS: cleanup.sh fails on list errors, bad shapes and partial pages (%d cases)" % len(bad_modes))
    print("PASS: CLEANUP_GOLDEN_EXTRA_FQDNS deletes only exact-match routing domains")
    print("PASS: prefix matches only at a \"-\" boundary")
    print("PASS: terminate-access records match on accountName, not name")


if __name__ == "__main__":
    main()
