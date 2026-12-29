#!/usr/bin/env bash

# Tests bin/apps/grafana-post.sh, the grafana app's post-deploy script, offline, with vault and kubectl stubs that log
# their calls. It must delete the Vault secret of a PushSecret's apps/<app>/<name> remoteKey, and ask the PushSecret to
# sync again, only when the secret exists and its custom metadata isn't managed-by: external-secrets, #397. It must
# leave alone a secret External Secrets wrote, one that doesn't exist yet, and a remoteKey outside apps/<app>/, change
# nothing when there's no PushSecret CRD, add VAULT_SECRETS_PREFIX to the path, and fail on any other Vault error.
# Needs jq.
# Usage: bin/ci-grafana-post-test.sh
# Version: 1.0

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
script="${ROOT_DIR}/bin/apps/grafana-post.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
failures=0

mkdir -p "${work}/bin"
# kubectl: get prints ${work}/pushsecrets.json, or fails when it's missing, as without the CRD. annotate is logged
cat > "${work}/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
echo "kubectl $*" >> "${STUB_LOG}"
case "$1" in
    get) [[ -f "${STUB_DIR}/pushsecrets.json" ]] || { echo 'error: the server does not have a resource type' >&2; exit 1; }
         cat "${STUB_DIR}/pushsecrets.json" ;;
    annotate) ;;
    *) exit 1 ;;
esac
STUB
# vault: kv metadata get prints ${work}/meta/<path with / as _>.json, prints ${work}/error as an error, or reports no
# value. kv metadata delete is logged
cat > "${work}/bin/vault" <<'STUB'
#!/usr/bin/env bash
echo "vault $*" >> "${STUB_LOG}"
path="${!#}"
file="${STUB_DIR}/meta/${path//\//_}.json"
case "$1 $2 $3" in
    "kv metadata get")
        if [[ -f "${STUB_DIR}/error" ]]; then cat "${STUB_DIR}/error" >&2; exit 2; fi
        [[ -f "${file}" ]] || { echo "No value found at ${path%%/*}/metadata/${path#*/}" >&2; exit 2; }
        cat "${file}" ;;
    "kv metadata delete") ;;
    *) exit 1 ;;
esac
STUB
chmod +x "${work}/bin/kubectl" "${work}/bin/vault"

function pushsecrets() {
    # pushsecrets <name> <remoteKey>...: one PushSecret per pair
    local items="[]"
    while [[ $# -gt 0 ]]; do
        items="$(jq --arg n "$1" --arg k "$2" '. + [{metadata: {name: $n}, spec: {data: [{match: {secretKey: "K",
            remoteRef: {remoteKey: $k, property: "K"}}}]}}]' <<< "${items}")"
        shift 2
    done
    jq -n --argjson items "${items}" '{items: $items}' > "${work}/pushsecrets.json"
}

function metadata() {
    # metadata <vault path> <managed-by or "">: the secret's metadata
    mkdir -p "${work}/meta"
    jq -n --arg m "$2" '{data: {custom_metadata: (if $m == "" then null else {"managed-by": $m} end)}}' \
        > "${work}/meta/${1//\//_}.json"
}

function run() {
    # run <name> <expected exit> <prefix>: runs the script, the stub log is in ${work}/log, its output in ${work}/out
    local name="$1" want="$2" prefix="$3" got=0
    : > "${work}/log"
    PATH="${work}/bin:${PATH}" STUB_LOG="${work}/log" STUB_DIR="${work}" appName=grafana nameSpace=grafana \
        VAULT_KV_MOUNT=secrets VAULT_SECRETS_PREFIX="${prefix}" bash "${script}" > "${work}/out" 2>&1 || got=$?
    if [[ "${got}" != "${want}" ]]; then
        echo "FAIL ${name}: exit ${got}, expected ${want}"; cat "${work}/out"; failures=$((failures + 1)); return 1
    fi
}

function expect() {
    # expect <name> <yes|no> <log line>: the stub log has, or hasn't, the line
    if grep -qxF -- "$3" "${work}/log"; then found=yes; else found=no; fi
    if [[ "${found}" != "$2" ]]; then
        echo "FAIL $1: expected '$3' $([[ "$2" == yes ]] && echo in || echo not in) the calls:"; cat "${work}/log"
        failures=$((failures + 1))
    fi
}

function reset() {
    rm -rf "${work}/meta" "${work}/pushsecrets.json" "${work}/error"
}

# A stale secret, written by an older deploy-apps.sh without managed-by, is deleted and the PushSecret synced again
reset
pushsecrets claude-grafana-viewer-token apps/grafana/claude-grafana-viewer-token
metadata secrets/apps/grafana/claude-grafana-viewer-token ""
if run stale 0 ""; then
    expect stale yes "vault kv metadata delete secrets/apps/grafana/claude-grafana-viewer-token"
    grep -q '^kubectl annotate pushsecrets.external-secrets.io claude-grafana-viewer-token -n grafana force-sync=[0-9]* --overwrite$' \
        "${work}/log" || { echo "FAIL stale: PushSecret not annotated"; cat "${work}/log"; failures=$((failures + 1)); }
fi

# Another manager's secret is deleted too, only External Secrets' own is kept
reset
pushsecrets claude-grafana-viewer-token apps/grafana/claude-grafana-viewer-token
metadata secrets/apps/grafana/claude-grafana-viewer-token someone-else
run other-manager 0 "" && expect other-manager yes "vault kv metadata delete secrets/apps/grafana/claude-grafana-viewer-token"

# A secret External Secrets wrote is left alone
reset
pushsecrets claude-grafana-viewer-token apps/grafana/claude-grafana-viewer-token
metadata secrets/apps/grafana/claude-grafana-viewer-token external-secrets
if run managed 0 ""; then
    expect managed no "vault kv metadata delete secrets/apps/grafana/claude-grafana-viewer-token"
    grep -q '^kubectl annotate' "${work}/log" && { echo "FAIL managed: PushSecret annotated"; failures=$((failures + 1)); }
fi

# A secret that isn't in Vault yet is left for the PushSecret to write
reset
pushsecrets claude-grafana-viewer-token apps/grafana/claude-grafana-viewer-token
run missing 0 "" && expect missing no "vault kv metadata delete secrets/apps/grafana/claude-grafana-viewer-token"

# VAULT_SECRETS_PREFIX, an external Vault's, is added to the path
reset
pushsecrets claude-grafana-viewer-token apps/grafana/claude-grafana-viewer-token
metadata secrets/clusters/c1/apps/grafana/claude-grafana-viewer-token ""
run prefix 0 "clusters/c1/" &&
    expect prefix yes "vault kv metadata delete secrets/clusters/c1/apps/grafana/claude-grafana-viewer-token"

# A remoteKey outside apps/<app>/, another app's or a nested path, is never touched
reset
pushsecrets other apps/loki/token nested apps/grafana/a/b
metadata secrets/apps/loki/token ""
metadata secrets/apps/grafana/a/b ""
if run outside 0 ""; then
    expect outside no "vault kv metadata get -format=json secrets/apps/loki/token"
    expect outside no "vault kv metadata get -format=json secrets/apps/grafana/a/b"
fi

# No PushSecret CRD, or none yet, changes nothing and passes
reset
if run no-crd 0 ""; then
    grep -q '^vault' "${work}/log" && { echo "FAIL no-crd: Vault called"; failures=$((failures + 1)); }
fi

# Any other Vault error, e.g. a denied read, fails the script, so deploy-apps.sh stops and says so
reset
pushsecrets claude-grafana-viewer-token apps/grafana/claude-grafana-viewer-token
echo "Error making API request. Code: 403. permission denied" > "${work}/error"
run denied 1 "" && expect denied no "vault kv metadata delete secrets/apps/grafana/claude-grafana-viewer-token"

# Without the deploy-apps.sh environment it fails
reset
got=0
env -u appName PATH="${work}/bin:${PATH}" nameSpace=grafana VAULT_KV_MOUNT=secrets bash "${script}" >/dev/null 2>&1 ||
    got=$?
[[ "${got}" != 0 ]] || { echo "FAIL no-env: passed without appName"; failures=$((failures + 1)); }

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} failure(s)"
    exit 1
fi
echo "bin/apps/grafana-post.sh: all cases passed"
