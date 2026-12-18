#!/usr/bin/env bash
# =============================================================================
# SPA Terraform Provider — E2E orphan sweeper
# =============================================================================
# Deletes every E2E resource (security groups, session/access policies,
# applications, routing domains, terminate-access machine/user records) whose
# name equals $PREFIX or starts with "$PREFIX-", via the SPA API. The name is
# the name field (terminate-access records: accountName) or, for routing
# domains, any DNS label of the fqdn. Idempotent; safe to re-run. Used as a
# safety net when `terraform destroy` fails or leaves orphans.
# Exits non-zero unless every list call returned a complete, well-formed
# response and every matching resource was deleted (or was already gone).
#
# Credentials are read from environment variables first (CI), then fall back to
# terraform.tfvars (local):
#   CITRIX_CUSTOMER_ID / CITRIX_CLIENT_ID / CITRIX_CLIENT_SECRET
#   SPA_BASE_URL (default https://api.cloud.com/accessSecurity)
#   SPA_TOKEN_URL (default https://api.cloud.com)
#   PREFIX (default "e2e")
#   CLEANUP_GOLDEN_EXTRA_FQDNS (optional) — space-separated routing-domain FQDNs
#     to delete on an exact match, for owned domains the prefix cannot match
#     (the golden IP/CIDR ranges). Set inline by run-golden.sh only.
#
# TLS verification is ON by default. Set INSECURE=1 to skip it (dev endpoints).
# =============================================================================
set -uo pipefail
cd "$(dirname "$0")" || exit 1

PREFIX="${PREFIX:-e2e}"

# --- resolve credentials: env first, then terraform.tfvars --------------------
# Anchor to `key =` so e.g. `citrix_customer_id` does not also match
# `citrix_customer_id_b` (which would load the wrong tenant's credentials).
read_tfvar() { grep -E "^[[:space:]]*$1[[:space:]]*=" terraform.tfvars 2>/dev/null | grep -oE '"[^"]+"' | tr -d '"' | head -1; }

CID="${CITRIX_CUSTOMER_ID:-$(read_tfvar citrix_customer_id)}"
CLID="${CITRIX_CLIENT_ID:-$(read_tfvar citrix_client_id)}"
CSEC="${CITRIX_CLIENT_SECRET:-$(read_tfvar citrix_client_secret)}"
BURL="${SPA_BASE_URL:-$(read_tfvar base_url)}"; BURL="${BURL:-https://api.cloud.com/accessSecurity}"
TURL="${SPA_TOKEN_URL:-$(read_tfvar token_url)}"; TURL="${TURL:-https://api.cloud.com}"

if [ -z "${CID}" ] || [ -z "${CLID}" ] || [ -z "${CSEC}" ]; then
  echo "cleanup: missing credentials (set CITRIX_CUSTOMER_ID/CLIENT_ID/CLIENT_SECRET or terraform.tfvars)" >&2
  exit 1
fi

TOK=$(curl -sS --connect-timeout 10 --max-time 60 -X POST "${TURL}/cctrustoauth2/${CID}/tokens/clients" \
  -H "Content-Type: application/x-www-form-urlencoded" \
  --data-urlencode "grant_type=client_credentials" \
  --data-urlencode "client_id=${CLID}" \
  --data-urlencode "client_secret=${CSEC}" \
  | python3 -c "import sys,json;print(json.load(sys.stdin)['access_token'])" 2>/dev/null || true)
# Fail closed: without a token every DELETE would 401 and the sweep would
# silently no-op, giving a false "clean" signal.
if [ -z "${TOK}" ]; then
  echo "cleanup: failed to acquire access token (auth/API error); aborting" >&2
  exit 1
fi
echo "cleanup: token acquired (len ${#TOK}); sweeping resources with prefix '${PREFIX}'"

export INSECURE="${INSECURE:-0}"
export BURL CID TOK PREFIX

# Bounded so a hung connection fails the sweep instead of hanging the job.
ccurl() { if [ "${INSECURE:-0}" = "1" ]; then curl -k --connect-timeout 10 --max-time 60 "$@"; else curl --connect-timeout 10 --max-time 60 "$@"; fi; }
export -f ccurl

# del_one <path_id> <id>: path_id is the id pre-encoded by the lister as one
# path segment, so the id cannot alter the URL structure.
del_one() {
  local path_id="$1" id="$2" code rc
  [ -n "$id" ] || return 0
  case "$path_id" in
    ""|.|..) printf '000 %s\n' "${id//[[:cntrl:]]/?}"; return 1 ;;
  esac
  code=$(ccurl -sS -X DELETE "${BURL}/${ENDPOINT}/${path_id}" \
    -H "Authorization: CWSAuth bearer=${TOK}" \
    -H "Citrix-CustomerId: ${CID}" \
    -o /dev/null -w '%{http_code}')
  rc=$?
  # Print the id as a %s argument, never inside curl's -w format; control chars shown as ?.
  printf '%s %s\n' "${code:-000}" "${id//[[:cntrl:]]/?}"
  return "$rc"
}
export -f del_one

# purge <endpoint> <id-field>
purge() {
  local endpoint="$1" id_field="$2" ids_file
  ids_file=$(mktemp)

  # On a list failure warn instead of a false "0 to delete". The response is an
  # {"items":[...],"totalNum":N} envelope (a bare array is also accepted).
  local raw
  if ! raw=$(ccurl -sS -f "${BURL}/${endpoint}?limit=-1" \
      -H "Authorization: CWSAuth bearer=${TOK}" \
      -H "Citrix-CustomerId: ${CID}" \
      -H "Accept: application/json"); then
    echo "== ${endpoint}: WARNING: list request failed (API error) — NOT a clean signal" >&2
    rm -f "$ids_file"; return 1
  fi

  # The lister writes NUL-terminated "<path_id> <id>" record pairs to $ids_file
  # and prints the kept count, then each skipped id (control chars as ?).
  local meta
  meta=$(mktemp)
  if ! printf '%s' "$raw" | EP="${endpoint}" ID_FIELD="${id_field}" IDS_FILE="$ids_file" python3 -c '
import sys, json, os, urllib.parse
p = os.environ["PREFIX"]; f = os.environ["ID_FIELD"]; ep = os.environ["EP"]
d = json.load(sys.stdin)
# The API answers {"items": [...], "totalNum": N}. Any other shape, or fewer
# items than totalNum (a partial page), is not a clean signal.
if isinstance(d, list):
    items = d
elif isinstance(d, dict) and isinstance(d.get("items"), list):
    items = d["items"]
    total = d.get("totalNum", d.get("total"))
    if isinstance(total, int) and not isinstance(total, bool) and total > len(items):
        sys.stderr.write("== %s: list returned %d of %d items\n" % (ep, len(items), total))
        sys.exit(3)
else:
    sys.stderr.write("== %s: unexpected list response shape\n" % ep)
    sys.exit(3)

def raw_bytes(s):
    try:
        return os.fsencode(s)
    except UnicodeEncodeError:
        return s.encode("utf-8", "surrogatepass")

def shown(s):
    s = "".join("?" if ord(c) < 32 or ord(c) == 127 else c for c in s)
    return s[:80] + "\u2026" if len(s) > 80 else s

# NL/CR/NUL would split an id into several targets; over 1 KiB, xargs could
# split its path_id/id pair and misalign every following pair.
def unsafe(i, b):
    return any(c in i for c in "\n\r\0") or len(b) > 1024

kept, skipped = 0, []
with open(os.environ["IDS_FILE"], "wb") as out:
    for a in items:
        if not isinstance(a, dict):
            continue
        # Terminate-access records are keyed by accountName; their optional
        # "name" is a display label and must not decide what gets deleted.
        if ep.startswith("terminateAccess/"):
            name = str(a.get("accountName") or "")
        else:
            name = str(a.get("name") or a.get("fqdn") or "")
        # Match at a "-" boundary, so "e2e-golden" does not hit "e2e-golden2-x".
        if not ((name == p or name.startswith(p + "-")) and f in a):
            continue
        i = str(a[f])
        if not i:
            continue
        b = raw_bytes(i)
        if unsafe(i, b):
            sys.stderr.write("== %s: WARNING: id contains newline/CR/NUL or exceeds 1024 bytes, NOT deleted: %s\n" % (ep, shown(i)))
            skipped.append(shown(i))
            continue
        out.write(urllib.parse.quote(b, safe="").encode() + b"\0" + b + b"\0")
        kept += 1
lines = [str(kept)] + skipped
sys.stdout.buffer.write("".join(l + "\n" for l in lines).encode("utf-8", "backslashreplace"))
' > "$meta"; then
    echo "== ${endpoint}: WARNING: could not parse list response — NOT a clean signal" >&2
    rm -f "$ids_file" "$meta"; return 1
  fi

  local n skipped
  n=$(head -n 1 "$meta")
  skipped=$(( $(wc -l < "$meta") - 1 ))
  rm -f "$meta"
  echo "== ${endpoint}: ${n} '${PREFIX}' resources to delete"
  local residual="$skipped"
  if [ "$n" -gt 0 ]; then
    export ENDPOINT="$endpoint"
    local results_file xrc
    results_file=$(mktemp)
    # del_one prints "<http_code> <id>"; keep the raw codes to check residuals.
    xargs -0 -x -n 2 -P 8 bash -c 'del_one "$1" "$2"' _ < "$ids_file" | tee "$results_file" | sort | uniq -c | sort -rn
    xrc=${PIPESTATUS[0]}
    # A DELETE is clean only on 2xx (deleted) or 404 (already gone); curl prints
    # 000 on transport failure. Anything else means the resource may remain.
    residual=$(awk -v r="$skipped" '$1 !~ /^2[0-9][0-9]$/ && $1 != "404" { c++ } END { print c+r }' "$results_file")
    # 123 = a del_one failed (counted from its own line); any other non-zero
    # means xargs aborted and some targets were never attempted.
    if [ "$xrc" -ne 0 ] && { [ "$xrc" -ne 123 ] || [ "$residual" -eq 0 ]; }; then
      echo "== ${endpoint}: WARNING: xargs failed (rc=${xrc}) — NOT a clean signal" >&2
      residual=$((residual + 1))
    fi
    rm -f "$results_file"
  fi
  rm -f "$ids_file"
  if [ "$residual" -gt 0 ]; then
    echo "== ${endpoint}: NOT clean — ${residual} of $((n + skipped)) target(s) failed to delete" >&2
    return 1
  fi
  return 0
}

# Routing domains cannot be deleted while enabled — the API returns HTTP 400
# ("notDisabled"). Mirror the provider's teardown: disable each matching domain
# with a PUT (using the exact Content-Type/nosniff headers the provider sends,
# otherwise the gateway replies 415) and then DELETE it.
purge_routing_domains() {
  local raw
  if ! raw=$(ccurl -sS -f "${BURL}/routingDomains?limit=-1" \
      -H "Authorization: CWSAuth bearer=${TOK}" \
      -H "Citrix-CustomerId: ${CID}" \
      -H "Accept: application/json"); then
    echo "== routingDomains: WARNING: list request failed (API error) — NOT a clean signal" >&2
    return 1
  fi

  printf '%s' "$raw" | ccurl_env python3 -c '
import sys, os, json, urllib.parse, urllib.request

prefix = os.environ["PREFIX"]
extra  = set(os.environ.get("CLEANUP_GOLDEN_EXTRA_FQDNS", "").split())
burl   = os.environ["BURL"]
cid    = os.environ["CID"]
tok    = os.environ["TOK"]
insecure = os.environ.get("INSECURE", "0") == "1"

d = json.load(sys.stdin)
# The API answers {"items": [...], "totalNum": N}. Any other shape, or fewer
# items than totalNum (a partial page), is not a clean signal.
if isinstance(d, list):
    items = d
elif isinstance(d, dict) and isinstance(d.get("items"), list):
    items = d["items"]
    total = d.get("totalNum", d.get("total"))
    if isinstance(total, int) and not isinstance(total, bool) and total > len(items):
        sys.stderr.write("== %s: list returned %d of %d items\n" % ("routingDomains", len(items), total))
        sys.exit(3)
else:
    sys.stderr.write("== %s: unexpected list response shape\n" % "routingDomains")
    sys.exit(3)

# Match domains where some DNS label is exactly $PREFIX or begins with
# "$PREFIX-". Golden resources are named "{prefix}-{suffix}", so PREFIX "e2e"
# matches labels "e2e-golden-web..." (and "api.e2e-golden-web..."), but NOT an
# unrelated label that merely starts with the prefix chars (e.g. "e2etools").
# This anchors the destructive sweep at a real label boundary. Splitting on "."
# also handles a leading "*." and matches the prefix in any label position.
def matches_prefix(fqdn, prefix):
    return any(label == prefix or label.startswith(prefix + "-")
               for label in fqdn.split("."))

# CLEANUP_GOLDEN_EXTRA_FQDNS are matched exactly, never by prefix, so only those domains are hit.
targets = [a for a in items if isinstance(a, dict)
           and (matches_prefix(str(a.get("fqdn", "")), prefix)
                or str(a.get("fqdn", "")) in extra)]
print("== routingDomains: %d %r resources to delete" % (len(targets), prefix))

ctx = None
if insecure:
    import ssl
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE

def req(method, fqdn, body=None):
    path = burl + "/routingDomains/" + urllib.parse.quote(fqdn, safe="")
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(path, data=data, method=method)
    r.add_header("Authorization", "CWSAuth bearer=" + tok)
    r.add_header("Citrix-CustomerId", cid)
    r.add_header("Accept", "application/json")
    if body is not None:
        r.add_header("Content-Type", "application/json; charset=utf-8")
        r.add_header("X-Content-Type-Options", "nosniff")
    try:
        with urllib.request.urlopen(r, context=ctx, timeout=60) as resp:
            return resp.status
    except urllib.error.HTTPError as e:
        return e.code
    except Exception as e:
        # Transport failure (DNS/TCP/TLS): return a string sentinel that ok()
        # treats as a residual, so it is never mistaken for a success status.
        return "ERROR: " + str(e)

def ok(status):
    # 2xx = deleted/disabled; 404 = already gone. Anything else (including the
    # transport-error string sentinel) means the resource may still be present.
    return isinstance(status, int) and (200 <= status < 300 or status == 404)

residual = 0
for a in targets:
    fqdn = a["fqdn"]
    if a.get("flag") != "disabled":
        body = {
            "fqdn":        fqdn,
            "type":        a.get("type", ""),
            "appType":     a.get("appType", ""),
            "comment":     a.get("comment", ""),
            "flag":        "disabled",
            "ip":          a.get("ip", False),
            "locationIds": a.get("locationIds", []),
        }
        ds = req("PUT", fqdn, body)
        print("  disable %s -> %s" % (fqdn, ds))
    xs = req("DELETE", fqdn)
    print("  delete  %s -> %s" % (fqdn, xs))
    if not ok(xs):
        residual += 1

if residual:
    print("== routingDomains: NOT clean — %d of %d target(s) failed to delete"
          % (residual, len(targets)), file=sys.stderr)
    sys.exit(1)
'
}

# ccurl_env: run a command with the credentials/config the python helper needs.
ccurl_env() { PREFIX="$PREFIX" CLEANUP_GOLDEN_EXTRA_FQDNS="${CLEANUP_GOLDEN_EXTRA_FQDNS:-}" BURL="$BURL" CID="$CID" TOK="$TOK" INSECURE="${INSECURE:-0}" "$@"; }

# Delete in reverse dependency order. Security groups and session policies use
# the SINGULAR endpoint. Every sweep fails loudly (non-zero) if a DELETE left a
# residual; run them all best-effort and aggregate, so one endpoint's orphan
# doesn't hide another's and the tenant is never reported clean while resources
# remain.
sweep_status=0
purge "securityGroup"  "id" || sweep_status=1
purge "sessionPolicy"  "id" || sweep_status=1
purge "accessPolicy"   "id" || sweep_status=1
purge "applications"   "id" || sweep_status=1
purge "terminateAccess/machine" "id" || sweep_status=1
purge "terminateAccess/user"    "id" || sweep_status=1
purge_routing_domains            || sweep_status=1

if [ "$sweep_status" -ne 0 ]; then
  echo "cleanup: NOT clean — one or more sweeps left residuals (see errors above)" >&2
  exit 1
fi

echo "cleanup: done"
