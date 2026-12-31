#!/usr/bin/env bash

# Tests bin/ci-orchestrator-config.sh offline, against a stand-in mac-k8s repository: its 1.0.0 server rejects an
# unknown config key, as the real 0.8.0 rejected actions.allowed, its 1.1.0 server reads it, and its chart renders the
# release's config into a ConfigMap's config.json. It passes when the pinned release reads the config the chart renders,
# and fails when it rejects it, when no commit released the imageTag, and when imageTag isn't x.y.z. Its 1.1.0 server
# also has a scheduler whose parse_rules rejects unknown keys and a maxRuns that isn't a whole number, and the chart
# renders scheduler values into scheduler.json: the check fails when the server rejects them, or reads another
# maxRuns than the release sets, and 1.0.0, which has no scheduler, isn't checked for them.
# Needs git, helm, yq and python3.
# Usage: bin/ci-orchestrator-config-test.sh
# Version: 1.1

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
CHECK="${ROOT_DIR}/bin/ci-orchestrator-config.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# The stand-in mac-k8s: a chart and two releases of the server's config loader
repo="${work}/mac-k8s"
chart="${repo}/local-cluster/apps/claude-orchestrator/chart"
pkg="${repo}/images/claude-orchestrator/claude_orchestrator"
mkdir -p "${chart}/templates" "${pkg}"
printf '%s\n' 'apiVersion: v2' 'name: claude-orchestrator' 'version: 1.0.0' > "${chart}/Chart.yaml"
printf '%s\n' 'imageTag: latest' 'config: {}' 'scheduler: {}' > "${chart}/values.yaml"
cat > "${chart}/templates/configmap.yaml" <<'CHART'
apiVersion: v1
kind: ConfigMap
metadata:
  name: claude-orchestrator
data:
  config.json: {{ .Values.config | toJson | quote }}
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: claude-orchestrator-scheduler
data:
  scheduler.json: {{ .Values.scheduler | toJson | quote }}
CHART
: > "${pkg}/__init__.py"
# config_py <known keys, a Python list>: a loader that rejects any other top-level key
function config_py() {
    cat > "${pkg}/config.py" <<PY
import json

KNOWN = $1


def load(path):
    with open(path) as f:
        data = json.load(f)
    unknown = set(data) - set(KNOWN)
    if unknown:
        raise ValueError(f"unknown keys {sorted(unknown)}")
    return data
PY
}
git -C "${repo}" init -q -b main
git -C "${repo}" config user.email test@example.com
git -C "${repo}" config user.name test
config_py '["dryRun"]'
echo 1.0.0 > "${repo}/images/claude-orchestrator/VERSION"
git -C "${repo}" add -A
git -C "${repo}" commit -q -m "1.0.0"
config_py '["dryRun", "newKey"]'
# A scheduler like the real one's: defaults overlaid with the file, unknown keys and a bad maxRuns rejected
cat > "${pkg}/scheduler.py" <<'PY'
DEFAULTS = {"enabled": True, "maxRuns": 2, "agentMemory": "1536Mi"}


def parse_rules(data):
    unknown = set(data) - set(DEFAULTS)
    if unknown:
        raise ValueError(f"unknown scheduler keys {sorted(unknown)}")
    rules = dict(DEFAULTS, **data)
    if not isinstance(rules["maxRuns"], int) or isinstance(rules["maxRuns"], bool) or rules["maxRuns"] < 0:
        raise ValueError("maxRuns must be a whole number, 0 or above")
    return rules
PY
echo 1.1.0 > "${repo}/images/claude-orchestrator/VERSION"
git -C "${repo}" add -A
git -C "${repo}" commit -q -m "1.1.0"
# A later commit that doesn't change the server, so the release commit, not main's, is the one checked
echo "# later" >> "${pkg}/config.py"
git -C "${repo}" commit -q -am "later"

# apps <name> <imageTag> <config YAML, flow style> [<scheduler YAML, flow style>]
function apps() {
    cat > "${work}/$1.yaml" <<APPS
apiVersion: fluxcd.controlplane.io/v1
kind: ResourceSetInputProvider
metadata:
  name: apps
  namespace: flux-system
spec:
  defaultValues:
    apps:
      - name: claude-orchestrator
        namespace: claude-orchestrator
        releases:
          - name: claude-orchestrator
            chart: ./local-cluster/apps/claude-orchestrator/chart
            values:
              imageTag: "$2"
              storageClass: \${storageClass}
              config: $3
              scheduler: ${4:-null}
APPS
    echo "${work}/$1.yaml"
}

failures=0
# expect <pass|fail> <description> <apps.yaml>...
function expect() {
    local want="$1" description="$2" got=pass
    shift 2
    if ! MAC_K8S_DIR="${repo}" "${CHECK}" "$@" > "${work}/out" 2>&1; then
        got=fail
    fi
    if [[ "${got}" != "${want}" ]]; then
        echo "FAIL: ${description}: expected ${want}, got ${got}" >&2
        sed 's/^/    /' "${work}/out" >&2
        failures=$((failures + 1))
    fi
}

expect pass "1.1.0 reads the new key" "$(apps a 1.1.0 '{dryRun: false, newKey: 1}')"
expect pass "1.0.0 with only the keys it knows" "$(apps a 1.0.0 '{dryRun: false}')"
expect pass "both clusters on 1.1.0" "$(apps a 1.1.0 '{newKey: 1}')" "$(apps b 1.1.0 '{dryRun: true}')"
expect fail "1.0.0 rejects the new key, as 0.8.0 rejected actions.allowed" "$(apps a 1.0.0 '{dryRun: false, newKey: 1}')"
expect fail "one cluster's pin rejects it" "$(apps a 1.1.0 '{newKey: 1}')" "$(apps b 1.0.0 '{newKey: 1}')"
expect fail "no commit released the imageTag" "$(apps a 1.2.0 '{dryRun: false}')"
expect fail "imageTag isn't x.y.z" "$(apps a latest '{dryRun: false}')"
expect pass "1.1.0 reads scheduler maxRuns 3" "$(apps a 1.1.0 '{dryRun: false}' '{maxRuns: 3}')"
expect pass "1.1.0 with the scheduler's defaults" "$(apps a 1.1.0 '{dryRun: false}' '{}')"
expect pass "1.0.0 has no scheduler to check" "$(apps a 1.0.0 '{dryRun: false}' '{maxRuns: 3}')"
expect fail "1.1.0 rejects an unknown scheduler key" "$(apps a 1.1.0 '{dryRun: false}' '{maxRun: 3}')"
expect fail "1.1.0 rejects a maxRuns that isn't a whole number" "$(apps a 1.1.0 '{dryRun: false}' '{maxRuns: "3"}')"
expect pass "no orchestrator app" "$(printf '%s\n' 'spec:' '  defaultValues:' '    apps: []' > "${work}/none.yaml"
    echo "${work}/none.yaml")"

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} test(s) failed" >&2
    exit 1
fi
echo "bin/ci-orchestrator-config.sh tests passed"
