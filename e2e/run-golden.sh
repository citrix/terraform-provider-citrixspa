#!/usr/bin/env bash
# =============================================================================
# SPA Terraform Provider — Customer A GOLDEN check  [scenario: golden]
# =============================================================================
# Applies the committed golden configuration (customer-a/) to the dedicated
# Customer A tenant and asserts there is NO drift (the live tenant matches the
# reference config). Replaces the old ephemeral "lifecycle" scenario.
#
# Model: create -> validate (no drift) -> tear down. Set DESTROY_AFTER=1 to
# destroy the golden resources at the end (CI default, and recommended locally so
# a tenant isn't left populated).
#
# Credentials: env (CITRIX_CUSTOMER_ID/CLIENT_ID/CLIENT_SECRET) or
# e2e/terraform.tfvars (Customer A keys).
#
# Names use the stable prefix "<name_prefix>-golden" (TF_VAR_name_prefix,
# default "e2e"; letters, digits, "_" and "-" only). The prefix is read back
# from Terraform after init, so it always matches what apply will use.
#   SWEEP_ORPHANS=1     with no golden resources in state, sweep orphaned golden
#                       resources before apply; and after a destroy that fails
#                       twice, sweep the leftovers. Only for serialized runs
#                       (CI sets it): a sweep deletes by name, not by state.
#   SWEEP_RETRY_DELAY   seconds between the two sweep attempts (default 15).
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
E2E_DIR="${SCRIPT_DIR}"
PROVIDER_DIR="$(cd "${E2E_DIR}/.." && pwd)"
GOLDEN_DIR="${E2E_DIR}/customer-a"

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
info()  { echo -e "${GREEN}[golden]${NC} $1"; }
warn()  { echo -e "${YELLOW}[golden]${NC} $1"; }
error() { echo -e "${RED}[golden]${NC} $1"; }

# Load Customer A credentials from terraform.tfvars if not in the environment.
TFVARS="${E2E_DIR}/terraform.tfvars"
load_tfvar() { grep -E "^[[:space:]]*$1[[:space:]]*=" "$TFVARS" 2>/dev/null | grep -oE '"[^"]+"' | tr -d '"' | head -1; }
if [ -f "${TFVARS}" ]; then
  : "${CITRIX_CUSTOMER_ID:=$(load_tfvar citrix_customer_id)}"
  : "${CITRIX_CLIENT_ID:=$(load_tfvar citrix_client_id)}"
  : "${CITRIX_CLIENT_SECRET:=$(load_tfvar citrix_client_secret)}"
  : "${SPA_BASE_URL:=$(load_tfvar base_url)}"
  : "${SPA_TOKEN_URL:=$(load_tfvar token_url)}"
fi
: "${CITRIX_CUSTOMER_ID:?set CITRIX_CUSTOMER_ID (Customer A)}"
: "${CITRIX_CLIENT_ID:?set CITRIX_CLIENT_ID (Customer A)}"
: "${CITRIX_CLIENT_SECRET:?set CITRIX_CLIENT_SECRET (Customer A)}"
BASE_URL="${SPA_BASE_URL:-https://api.cloud.com/accessSecurity}"
TOKEN_URL="${SPA_TOKEN_URL:-https://api.cloud.com}"

export TF_VAR_citrix_customer_id="${CITRIX_CUSTOMER_ID}"
export TF_VAR_citrix_client_id="${CITRIX_CLIENT_ID}"
export TF_VAR_citrix_client_secret="${CITRIX_CLIENT_SECRET}"
export TF_VAR_base_url="${BASE_URL}"
export TF_VAR_token_url="${TOKEN_URL}"

TERRAFORMRC="${E2E_DIR}/.terraformrc"
export TF_CLI_CONFIG_FILE="${TERRAFORMRC}"

# TF_CLI_ARGS* can pass -var/-var-file to apply or destroy only, so the names
# they use would differ from the prefix read below and the sweep would target
# the wrong resources.
if [ -n "$(compgen -e | grep '^TF_CLI_ARGS')" ]; then
  error "unset $(compgen -e | grep '^TF_CLI_ARGS' | tr '\n' ' ')— set variables with TF_VAR_* instead"
  exit 1
fi

# A sweep deletes through the API with the credentials above, while apply uses
# whatever customer-a/ resolves to. A local tfvars, *_override.tf or edited
# file there could point apply at another tenant or other names, so a sweep
# is only allowed when customer-a/ matches git exactly, apart from the files
# Terraform itself writes there.
if [ "${SWEEP_ORPHANS:-0}" = "1" ]; then
  if ! local_files="$(git -C "${GOLDEN_DIR}" status --porcelain --ignored=matching --untracked-files=all -- . 2>&1)"; then
    error "SWEEP_ORPHANS=1 needs customer-a/ in a git checkout: ${local_files}"
    exit 1
  fi
  local_files="$(printf '%s\n' "${local_files}" | grep -vE 'customer-a/(\.terraform/|\.terraform\.lock\.hcl$|\.terraform\.tfstate\.lock\.info$|terraform\.tfstate(\.backup)?$|terraform\.tfstate\.d/)' | grep .)"
  # Files marked skip-worktree/assume-unchanged hide their edits from status.
  hidden="$(git -C "${GOLDEN_DIR}" ls-files -v -- . | grep -E '^([a-z]|S) ')"
  local_files="${local_files}${hidden:+$'\n'${hidden}}"
  local_files="$(printf '%s\n' "${local_files}" | grep .)"
  if [ -n "${local_files}" ]; then
    error "SWEEP_ORPHANS=1 refuses to run with local changes in customer-a/ (they could change the tenant or names apply uses):"
    printf '%s\n' "${local_files}" >&2
    exit 1
  fi
fi

# Delete '<prefix>-golden' resources and the golden IP routing domains via the
# API. Retried once after a pause: a single transient 5xx on a list call must
# not fail a run that would otherwise pass.
sweep_golden() {
  local attempt
  for attempt in 1 2; do
    CLEANUP_GOLDEN_EXTRA_FQDNS="${GOLDEN_IP_DOMAINS}" CITRIX_CUSTOMER_ID="${CITRIX_CUSTOMER_ID}" \
      CITRIX_CLIENT_ID="${CITRIX_CLIENT_ID}" CITRIX_CLIENT_SECRET="${CITRIX_CLIENT_SECRET}" \
      SPA_BASE_URL="${BASE_URL}" SPA_TOKEN_URL="${TOKEN_URL}" PREFIX="${GOLDEN_PREFIX}" \
      "${E2E_DIR}/cleanup.sh" && return 0
    if [ "${attempt}" -eq 1 ]; then
      warn "sweep failed — retrying in ${SWEEP_RETRY_DELAY:-15}s"
      sleep "${SWEEP_RETRY_DELAY:-15}"
    fi
  done
  return 1
}

# Print the resources in the golden state of the current workspace. Returns 0
# when the state was read, or when Terraform reports that no state exists yet
# (it exits 1 for that too); non-zero for any other failure, e.g. a corrupt or
# unreadable state. The sweep only runs after a 0 here.
golden_state_resources() {
  local out err rc
  err="$(mktemp)"
  out="$(terraform -chdir="${GOLDEN_DIR}" state list 2>"${err}")"; rc=$?
  if [ "${rc}" -ne 0 ] && grep -q "No state file was found" "${err}"; then
    rc=0; out=""
  fi
  [ "${rc}" -ne 0 ] && cat "${err}" >&2
  rm -f "${err}"
  printf '%s' "${out}"
  return "${rc}"
}
STATE_UNREADABLE=0
# Set just before apply. Until then this run has created nothing, so the
# teardown must not destroy or sweep (e.g. after a failed provider build).
REACHED_APPLY=0

teardown() {
  local rc=$?
  if [ "${REACHED_APPLY}" != "1" ]; then
    :
  elif [ "${STATE_UNREADABLE}" = "1" ]; then
    warn "golden state unreadable — skipping destroy and sweep; inspect the customer-a/ state"
  elif [ "${DESTROY_AFTER:-0}" = "1" ]; then
    info "DESTROY_AFTER=1 — destroying golden resources..."
    # Retry once (transient API 5xx), then, with SWEEP_ORPHANS=1, fall back to
    # the sweep so the tenant is left clean. Needing the sweep still fails the
    # run, so a broken destroy/Delete is never reported green. Without
    # SWEEP_ORPHANS=1 never sweep: the destroy may have failed on a state lock
    # held by another run whose resources carry the same names.
    if ! terraform -chdir="${GOLDEN_DIR}" destroy -auto-approve -input=false; then
      warn "golden destroy errored — retrying once"
      if ! terraform -chdir="${GOLDEN_DIR}" destroy -auto-approve -input=false; then
        if [ "${SWEEP_ORPHANS:-0}" != "1" ]; then
          error "golden destroy failed — not sweeping (SWEEP_ORPHANS is not 1); remove leftovers with: PREFIX='${GOLDEN_PREFIX}' ./cleanup.sh"
        elif ! golden_state_resources >/dev/null; then
          error "golden destroy failed and the state is unreadable — not sweeping; inspect the customer-a/ state"
        else
          warn "golden destroy failed again — sweeping '${GOLDEN_PREFIX}' resources via the API"
          if sweep_golden; then
            error "terraform destroy failed; the sweep removed the leftovers, but the run fails so the destroy failure is visible"
          else
            error "golden teardown left resources on the tenant"
          fi
        fi
        [ "${rc}" -eq 0 ] && rc=1
      fi
    fi
  fi
  exit "${rc}"
}
trap teardown EXIT
# On SIGTERM/SIGINT (CI cancel or timeout) exit through the trap only after the
# running terraform command returns (terraform runs directly in this shell,
# never in a subshell, so this holds on any bash version), so teardown never runs while apply is
# still creating resources, and the run never reports success.
trap 'exit 143' TERM
trap 'exit 130' INT

# --- build + install provider -------------------------------------------------
info "Building and installing the provider..."
( cd "${PROVIDER_DIR}" && make build && make install-local ) || { error "provider build/install failed"; exit 1; }

PLUGIN_DIR="${TF_PLUGIN_DIR:-$HOME/.terraform.d/plugins}"
cat > "${TERRAFORMRC}" <<EOF
provider_installation {
  filesystem_mirror { path = "${PLUGIN_DIR}" include = ["registry.terraform.io/citrix/citrixspa"] }
  direct { exclude = ["registry.terraform.io/citrix/citrixspa"] }
}
EOF

# --- apply golden config + assert no drift ------------------------------------
info "terraform init (customer-a)"
terraform -chdir="${GOLDEN_DIR}" init -reconfigure -input=false || exit 1
# The empty-state check below is per workspace; names are not. Only sweep from
# the default workspace, so another workspace's empty state never authorizes a
# sweep of resources the default state still tracks.
if [ "${SWEEP_ORPHANS:-0}" = "1" ]; then
  ws="$(terraform -chdir="${GOLDEN_DIR}" workspace show)" || exit 1
  if [ "${ws}" != "default" ]; then
    error "SWEEP_ORPHANS=1 needs the default workspace (current: '${ws}')"
    exit 1
  fi
fi

# Read the prefix and the golden IP routing domains back from the config, so
# tfvars files, *_override.tf files and TF_VAR_* count exactly as they do for
# apply. "terraform console" evaluates offline and takes no state lock.
tf_string() {
  local v
  v="$(printf '%s\n' "$1" | terraform -chdir="${GOLDEN_DIR}" console -no-color)" || return 1
  [[ "${v}" =~ ^\"([^\"\\]*)\"$ ]] || return 1
  printf '%s' "${BASH_REMATCH[1]}"
}
NAME_PREFIX="$(tf_string var.name_prefix)" || { error "could not read var.name_prefix from customer-a/"; exit 1; }
# The sweep matches routing domains on single DNS labels at a "-" boundary, so
# the prefix must be one non-empty label.
if ! [[ "${NAME_PREFIX}" =~ ^[A-Za-z0-9_-]+$ ]]; then
  error "name_prefix \"${NAME_PREFIX}\" is not allowed — use letters, digits, \"_\" and \"-\" only"
  exit 1
fi
GOLDEN_PREFIX="$(tf_string local.prefix)"
if [ "${GOLDEN_PREFIX}" != "${NAME_PREFIX}-golden" ]; then
  error "local.prefix in customer-a/ is \"${GOLDEN_PREFIX}\", expected \"${NAME_PREFIX}-golden\""
  exit 1
fi
# The IP/CIDR routing domains carry no name prefix, so they are swept by exact
# value. Every prefix uses the same ones: a different prefix does not isolate
# two runs on one tenant.
GOLDEN_IP_DOMAINS=""
for l in ztna_cidr ztna_range; do
  if ! v="$(tf_string "local.${l}")" || ! [[ "${v}" =~ ^[0-9./-]+$ ]]; then
    error "could not read local.${l} from customer-a/"
    exit 1
  fi
  GOLDEN_IP_DOMAINS="${GOLDEN_IP_DOMAINS:+${GOLDEN_IP_DOMAINS} }${v}"
done
info "golden prefix: '${GOLDEN_PREFIX}'"

if ! state_resources="$(golden_state_resources)"; then
  error "cannot read the customer-a/ state — refusing to sweep or destroy"
  STATE_UNREADABLE=1
  exit 1
fi
# Opt-in (CI sets SWEEP_ORPHANS=1; its concurrency group serializes runs on the
# tenant). With no golden resources in state, any on the tenant are orphans of
# an earlier run: sweep them so the apply does not hit 409. Off by default so a
# local run from a fresh clone never deletes another run's resources.
if [ -z "${state_resources}" ] && [ "${SWEEP_ORPHANS:-0}" = "1" ]; then
  info "SWEEP_ORPHANS=1 and no golden resources in state — sweeping orphaned '${GOLDEN_PREFIX}' resources"
  sweep_golden || { error "pre-apply sweep failed"; exit 1; }
fi

REACHED_APPLY=1
info "terraform apply (create golden resources)"
terraform -chdir="${GOLDEN_DIR}" apply -auto-approve -input=false || { error "golden apply failed"; exit 1; }

info "Drift check: terraform plan (expecting no changes)"
terraform -chdir="${GOLDEN_DIR}" plan -detailed-exitcode -input=false
plan_rc=$?
if [ "${plan_rc}" -eq 2 ]; then
  error "GOLDEN DRIFT DETECTED: Customer A does not match customer-a/ config."
  exit 1
elif [ "${plan_rc}" -ne 0 ]; then
  error "terraform plan errored (exit ${plan_rc})."
  exit 1
fi

info "Golden check PASSED — Customer A matches the reference config (no drift)."
