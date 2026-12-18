#!/usr/bin/env python3
"""Offline check of run-golden.sh control flow: prefix validation, the
SWEEP_ORPHANS gates (including the clean customer-a/ requirement), teardown exit codes and signal handling. Runs a copy of
the script against fake make/terraform/cleanup.sh in a temp dir; no tenant."""
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(HERE, "..", "run-golden.sh")

FAKE_TERRAFORM = r'''#!/usr/bin/env bash
ev() { echo "$1" >> "${FAKE_EVENTS}"; }
case "$1" in -chdir=*) cd "${1#-chdir=}" || exit 1; shift ;; esac
case "$1" in
  workspace) echo "${FAKE_WS:-default}" ;;
  init) exit 0 ;;
  console)
    read -r expr
    case "${expr}" in
      var.name_prefix)  printf '"%s"\n' "${FAKE_PREFIX-e2e}" ;;
      local.prefix)     printf '"%s-golden"\n' "${FAKE_PREFIX-e2e}" ;;
      local.ztna_cidr)  echo '"10.60.0.0/24"' ;;
      local.ztna_range) echo '"10.60.1.1-10.60.1.50"' ;;
      *) exit 1 ;;
    esac ;;
  state)
    case "${FAKE_STATE:-empty}" in
      empty) echo "No state file was found!" >&2; exit 1 ;;
      corrupt) exit 1 ;;
      *) echo "citrixspa_application.web" ;;
    esac ;;
  apply)
    ev APPLY_START
    if [ -n "${FAKE_APPLY_SLOW:-}" ]; then
      trap 'ev APPLY_SIGNALLED' TERM INT
      for _ in $(seq 1 15); do sleep 0.1; done
    fi
    ev APPLY_END
    exit "${FAKE_APPLY_RC:-0}" ;;
  plan) exit "${FAKE_PLAN_RC:-0}" ;;
  destroy) ev DESTROY; exit "${FAKE_DESTROY_RC:-0}" ;;
esac
'''
FAKE_CLEANUP = '''#!/usr/bin/env bash
echo "SWEEP ${PREFIX}|${CLEANUP_GOLDEN_EXTRA_FQDNS}" >> "${FAKE_EVENTS}"
exit "${FAKE_SWEEP_RC:-0}"
'''
IPS = "10.60.0.0/24 10.60.1.1-10.60.1.50"


def write(path, text):
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, 0o755)


def setup(root):
    e2e = os.path.join(root, "e2e")
    os.makedirs(os.path.join(e2e, "customer-a"))
    os.makedirs(os.path.join(root, "bin"))
    shutil.copy(SCRIPT, os.path.join(e2e, "run-golden.sh"))
    write(os.path.join(e2e, "cleanup.sh"), FAKE_CLEANUP)
    # Never parsed by the fake terraform; kept so older script versions that
    # grep main.tf can be run against this test.
    write(os.path.join(e2e, "customer-a", "main.tf"),
          'locals {\n  ztna_cidr  = "10.60.0.0/24"\n  ztna_range = "10.60.1.1-10.60.1.50"\n}\n')
    write(os.path.join(root, "bin", "terraform"), FAKE_TERRAFORM)
    write(os.path.join(root, "bin", "make"), "#!/bin/sh\nexit 0\n")
    # SWEEP_ORPHANS=1 requires customer-a/ to match git. Use the real
    # .gitignore, so ignored local files (terraform.tfvars) are covered too.
    shutil.copy(os.path.join(os.path.dirname(SCRIPT), ".gitignore"), os.path.join(e2e, ".gitignore"))
    git = ["git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"]
    subprocess.run(git + ["init", "-q"], check=True)
    subprocess.run(git + ["add", "-A"], check=True)
    subprocess.run(git + ["commit", "-q", "-m", "init"], check=True)
    return e2e


def local_file(e2e, name):
    """Create a file in customer-a/ for one case; returns a cleanup callable."""
    path = os.path.join(e2e, "customer-a", name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write('citrix_customer_id = "other"\n')
    return lambda: os.remove(path)


def env_for(root, extra):
    env = {"PATH": os.path.join(root, "bin") + os.pathsep + os.environ["PATH"],
           "HOME": root, "FAKE_EVENTS": os.path.join(root, "events"),
           "CITRIX_CUSTOMER_ID": "c", "CITRIX_CLIENT_ID": "i", "CITRIX_CLIENT_SECRET": "s",
           "SWEEP_RETRY_DELAY": "0"}
    env.update(extra)
    return env


def events(root):
    try:
        with open(os.path.join(root, "events")) as f:
            return f.read().split("\n")[:-1]
    except FileNotFoundError:
        return []


def run(root, e2e, **extra):
    if os.path.exists(os.path.join(root, "events")):
        os.remove(os.path.join(root, "events"))
    p = subprocess.run(["bash", os.path.join(e2e, "run-golden.sh")], env=env_for(root, extra),
                       capture_output=True, text=True, timeout=60)
    return p.returncode, events(root)


def run_signalled(root, e2e, group, **extra):
    if os.path.exists(os.path.join(root, "events")):
        os.remove(os.path.join(root, "events"))
    p = subprocess.Popen(["bash", os.path.join(e2e, "run-golden.sh")], env=env_for(root, extra),
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    deadline = time.time() + 30
    while "APPLY_START" not in events(root) and time.time() < deadline:
        time.sleep(0.05)
    if group:
        os.killpg(p.pid, signal.SIGTERM)
    else:
        os.kill(p.pid, signal.SIGTERM)
    return p.wait(timeout=60), events(root)


def main():
    root = tempfile.mkdtemp()
    e2e = setup(root)
    cases = [
        ("clean run sweeps orphans, applies, destroys",
         dict(SWEEP_ORPHANS="1", DESTROY_AFTER="1"),
         0, ["SWEEP e2e-golden|" + IPS, "APPLY_START", "APPLY_END", "DESTROY"]),
        ("prefix comes from terraform, not the environment",
         dict(SWEEP_ORPHANS="1", FAKE_PREFIX="bob"),
         0, ["SWEEP bob-golden|" + IPS, "APPLY_START", "APPLY_END"]),
        ("no sweep without SWEEP_ORPHANS=1",
         dict(), 0, ["APPLY_START", "APPLY_END"]),
        ("no pre-sweep when state has golden resources",
         dict(SWEEP_ORPHANS="1", FAKE_STATE="has"), 0, ["APPLY_START", "APPLY_END"]),
        ("dotted prefix rejected", dict(SWEEP_ORPHANS="1", FAKE_PREFIX="team.blue"), 1, []),
        ("empty prefix rejected", dict(SWEEP_ORPHANS="1", FAKE_PREFIX=""), 1, []),
        ("TF_CLI_ARGS_apply rejected",
         dict(SWEEP_ORPHANS="1", TF_CLI_ARGS_apply="-var=name_prefix=bob"), 1, []),
        ("unreadable state: no sweep, apply or destroy",
         dict(SWEEP_ORPHANS="1", DESTROY_AFTER="1", FAKE_STATE="corrupt"), 1, []),
        ("failed destroy without SWEEP_ORPHANS=1 fails and does not sweep",
         dict(DESTROY_AFTER="1", FAKE_STATE="has", FAKE_DESTROY_RC="1"),
         1, ["APPLY_START", "APPLY_END", "DESTROY", "DESTROY"]),
        ("failed destroy with SWEEP_ORPHANS=1 sweeps and still fails",
         dict(SWEEP_ORPHANS="1", DESTROY_AFTER="1", FAKE_STATE="has", FAKE_DESTROY_RC="1"),
         1, ["APPLY_START", "APPLY_END", "DESTROY", "DESTROY", "SWEEP e2e-golden|" + IPS]),
        ("failed apply fails and still destroys",
         dict(DESTROY_AFTER="1", FAKE_APPLY_RC="1"), 1, ["APPLY_START", "APPLY_END", "DESTROY"]),
        ("drift fails the run", dict(FAKE_PLAN_RC="2"), 1, ["APPLY_START", "APPLY_END"]),
    ]
    # Local files in customer-a/ could point apply at another tenant, so a
    # sweep is refused; files Terraform writes itself are allowed.
    for f in ("terraform.tfvars", "x.auto.tfvars.json", "zz_override.tf"):
        cases.append(("SWEEP_ORPHANS=1 refused with local customer-a/" + f,
                      dict(SWEEP_ORPHANS="1", _file=f), 1, []))
    cases.append(("SWEEP_ORPHANS=1 refused in a non-default workspace",
                  dict(SWEEP_ORPHANS="1", FAKE_WS="other"), 1, []))
    cases.append(("local customer-a/ file allowed without SWEEP_ORPHANS",
                  dict(_file="terraform.tfvars"), 0, ["APPLY_START", "APPLY_END"]))
    for f in ("terraform.tfstate", ".terraform.lock.hcl", ".terraform/providers/p"):
        cases.append(("Terraform's own customer-a/" + f + " allowed",
                      dict(SWEEP_ORPHANS="1", _file=f), 0,
                      ["SWEEP e2e-golden|" + IPS, "APPLY_START", "APPLY_END"]))
    failures = []
    for name, extra, want_rc, want_events in cases:
        extra = dict(extra)
        undo = local_file(e2e, extra.pop("_file")) if "_file" in extra else (lambda: None)
        try:
            rc, got = run(root, e2e, **extra)
        finally:
            undo()
        if (rc == 0) != (want_rc == 0) or got != want_events:
            failures.append("%s: rc=%d events=%r, want rc=%d events=%r" % (name, rc, got, want_rc, want_events))
    # Edits to tracked files count, including ones hidden by skip-worktree.
    main_tf = os.path.join(e2e, "customer-a", "main.tf")
    original = open(main_tf).read()
    for hide in (False, True):
        name = "SWEEP_ORPHANS=1 refused with an edited%s tracked file" % (" skip-worktree" if hide else "")
        with open(main_tf, "a") as f:
            f.write("# local edit\n")
        if hide:
            subprocess.run(["git", "-C", root, "update-index", "--skip-worktree", "e2e/customer-a/main.tf"], check=True)
        rc, got = run(root, e2e, SWEEP_ORPHANS="1")
        if hide:
            subprocess.run(["git", "-C", root, "update-index", "--no-skip-worktree", "e2e/customer-a/main.tf"], check=True)
        with open(main_tf, "w") as f:
            f.write(original)
        if rc == 0 or got:
            failures.append("%s: rc=%d events=%r" % (name, rc, got))
    for group in (False, True):
        name = "SIGTERM to the %s during apply" % ("process group" if group else "script")
        rc, got = run_signalled(root, e2e, group, DESTROY_AFTER="1", FAKE_APPLY_SLOW="1", FAKE_STATE="has")
        # Teardown must wait for apply to return, and the run must not pass.
        if rc == 0 or "DESTROY" not in got or "APPLY_END" not in got or got.index("APPLY_END") > got.index("DESTROY"):
            failures.append("%s: rc=%d events=%r" % (name, rc, got))
    shutil.rmtree(root, ignore_errors=True)
    if failures:
        for f in failures:
            print("FAIL: " + f)
        sys.exit(1)
    print("PASS: run-golden.sh control flow (%d cases + 2 tracked-edit + 2 signal cases)" % len(cases))


if __name__ == "__main__":
    main()
