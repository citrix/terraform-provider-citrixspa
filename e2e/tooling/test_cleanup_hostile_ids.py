#!/usr/bin/env python3
import atexit
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(HERE, "..", "cleanup.sh")
ID_ENDPOINTS = ["securityGroup", "sessionPolicy", "accessPolicy", "applications",
                "terminateAccess/machine", "terminateAccess/user"]
# Terminate-access records have an empty "name" and are matched on accountName.
ACCOUNT_NAME_ENDPOINTS = {"terminateAccess/machine", "terminateAccess/user"}
WORK = tempfile.mkdtemp(prefix="cleanup-hostile-")
MARK = os.path.join(WORK, "injected")
atexit.register(shutil.rmtree, WORK, True)
HOSTILE = [
    'a"b',
    "a'b",
    "x$(touch %s)" % MARK,
    'x"; touch %s; echo "' % MARK,
    "x'; touch %s; echo '" % MARK,
    "a b",
    "-rf",
    "--help",
    "a/b",
    "..",
    ".",
    "%{http_code}",
    "x%{url}y",
    "",
]
SPLIT = ["e2e-x%svictim" % sep for sep in ("\n", "\r", "\0")]
SPLIT_SHOWN = "e2e-x?victim"
OVERSIZED = "x/../VICTIM?" + "a" * 70000
OVERSIZED_SHOWN = OVERSIZED[:80] + "\u2026"
NORMALS = ["normal-1", "normal-2"]
MODE = {"ids": HOSTILE}
DELETES = []
LOCK = threading.Lock()


def status_for(raw_id):
    if raw_id == "normal-2":
        return 202
    return 500 if "%{" in raw_id else 204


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

    def do_GET(self):
        endpoint = self.path.split("?")[0].split("/accessSecurity/", 1)[-1]
        if endpoint in ACCOUNT_NAME_ENDPOINTS:
            items = [{"id": h, "name": "", "accountName": "e2e-item"} for h in MODE["ids"]]
        elif endpoint in ID_ENDPOINTS:
            items = [{"id": h, "name": "e2e-item"} for h in MODE["ids"]]
        else:
            items = []
        self.reply(200, json.dumps({"items": items}).encode())

    def do_DELETE(self):
        with LOCK:
            DELETES.append(self.path)
        segment = self.path.rsplit("/", 1)[-1]
        self.reply(status_for(urllib.parse.unquote(segment)))


def expected_line(raw_id):
    if urllib.parse.quote(raw_id, safe="") in ("", ".", ".."):
        return "000 %s" % raw_id
    return "%d %s" % (status_for(raw_id), raw_id)


def run_script(base):
    env = {
        "PATH": os.environ["PATH"],
        "HOME": WORK,
        "CITRIX_CUSTOMER_ID": "cust",
        "CITRIX_CLIENT_ID": "client",
        "CITRIX_CLIENT_SECRET": "secret",
        "SPA_BASE_URL": base + "/accessSecurity",
        "SPA_TOKEN_URL": base,
        "PREFIX": "e2e",
    }
    return subprocess.run(["bash", SCRIPT], env=env, capture_output=True, text=True, timeout=120)


def check_split(base):
    MODE["ids"] = SPLIT
    with LOCK:
        DELETES[:] = []
    proc = run_script(base)
    failures = []
    for path in DELETES:
        segment = urllib.parse.unquote(path.rsplit("/", 1)[-1])
        if segment == "victim" or segment.endswith("victim"):
            failures.append("split id reached DELETE %r" % path)
    if DELETES:
        failures.append("split ids must not be deleted at all, got %r" % sorted(DELETES))
    if proc.returncode == 0:
        failures.append("split ids were reported clean (exit 0)")
    warnings = [l for l in proc.stderr.splitlines() if "WARNING" in l and SPLIT_SHOWN in l]
    if len(warnings) != len(SPLIT) * len(ID_ENDPOINTS):
        failures.append("expected %d split-id warnings, got %d" % (len(SPLIT) * len(ID_ENDPOINTS), len(warnings)))
    for ep in ID_ENDPOINTS:
        if "== %s: NOT clean" % ep not in proc.stderr:
            failures.append("%s not reported NOT clean for split ids" % ep)
    return failures, proc


def check_oversized(base):
    MODE["ids"] = [OVERSIZED] + NORMALS
    with LOCK:
        DELETES[:] = []
    proc = run_script(base)
    failures = []
    for path in DELETES:
        if "VICTIM" in urllib.parse.unquote(path) or "a" * 1000 in path:
            failures.append("oversized id reached DELETE %r" % path[:120])
    want_paths = sorted("/accessSecurity/%s/%s" % (ep, n) for ep in ID_ENDPOINTS for n in NORMALS)
    if sorted(p[:200] for p in DELETES) != want_paths:
        failures.append("oversized-run DELETE paths differ: got %r want %r" % (sorted(p[:120] for p in DELETES), want_paths))
    for n in NORMALS:
        lines = [l for l in proc.stdout.splitlines() if re.match(r"^\s*1 %d %s$" % (status_for(n), n), l)]
        if len(lines) != len(ID_ENDPOINTS):
            failures.append("expected %d '%d %s' lines, got %d" % (len(ID_ENDPOINTS), status_for(n), n, len(lines)))
    if any("VICTIM" in l for l in proc.stdout.splitlines()):
        failures.append("oversized id reported as a DELETE result")
    if proc.returncode == 0:
        failures.append("oversized id was reported clean (exit 0)")
    warnings = [l for l in proc.stderr.splitlines() if "WARNING" in l and l.endswith(OVERSIZED_SHOWN)]
    if len(warnings) != len(ID_ENDPOINTS):
        failures.append("expected %d truncated oversized-id warnings, got %d" % (len(ID_ENDPOINTS), len(warnings)))
    for ep in ID_ENDPOINTS:
        if "== %s: NOT clean" % ep not in proc.stderr:
            failures.append("%s not reported NOT clean for the oversized id" % ep)
    return failures, proc


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), Stub)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = "http://127.0.0.1:%d" % server.server_address[1]
    proc = run_script(base)
    hostile_deletes = list(DELETES)
    split_failures, split_proc = check_split(base)
    over_failures, over_proc = check_oversized(base)
    server.shutdown()

    failures = []
    if os.path.exists(MARK):
        failures.append("injected command ran")

    seen = set()
    for line in proc.stdout.splitlines():
        m = re.match(r"^\s*\d+ (\d{3} .*)$", line)
        if m:
            seen.add(m.group(1))
    for raw_id in HOSTILE:
        if raw_id == "":
            continue
        want = expected_line(raw_id)
        if want not in seen:
            failures.append("missing output line %r" % want)

    want_failing = {expected_line(h) for h in HOSTILE if h != "" and not expected_line(h).startswith("2")}
    got_failing = {s for s in seen if not s.startswith("2")}
    if got_failing != want_failing:
        failures.append("non-2xx lines differ: got %r want %r" % (sorted(got_failing), sorted(want_failing)))

    expected_paths = sorted(
        "/accessSecurity/%s/%s" % (ep, urllib.parse.quote(h, safe=""))
        for ep in ID_ENDPOINTS
        for h in HOSTILE
        if urllib.parse.quote(h, safe="") not in ("", ".", "..")
    )
    if sorted(hostile_deletes) != expected_paths:
        failures.append("DELETE paths differ: got %r want %r" % (sorted(hostile_deletes), expected_paths))

    if failures or split_failures or over_failures:
        for f in failures + split_failures + over_failures:
            print("FAIL: %s" % f)
        for p in (proc, split_proc, over_proc):
            sys.stdout.write(p.stdout[-2000:])
            sys.stderr.write(p.stderr[-2000:])
        return 1
    print("PASS: cleanup.sh treats hostile ids as data (%d ids x %d endpoints)" % (len(HOSTILE), len(ID_ENDPOINTS)))
    print("PASS: cleanup.sh skips and reports %d newline/CR/NUL ids x %d endpoints" % (len(SPLIT), len(ID_ENDPOINTS)))
    print("PASS: cleanup.sh skips an oversized id without misaligning %d endpoints" % len(ID_ENDPOINTS))
    return 0


if __name__ == "__main__":
    sys.exit(main())
