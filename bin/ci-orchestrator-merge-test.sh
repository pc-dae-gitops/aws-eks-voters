#!/usr/bin/env bash

# Tests bin/ci-orchestrator-merge.sh offline, with sample apps.yaml files and claude.yaml files served from a local
# stand-in for raw.githubusercontent.com: it passes when a repository with merge: true passes merge-on-approval: false,
# and fails when it doesn't, when merge differs between the clusters, when the server is in dry run, when this
# repository turns the merge job off without merge: true, when another repository's claude.yaml can't be read, and
# when config.mergeWaitMinutes is below 60, not a whole number, or differs between the clusters.
# Needs python3, yq and curl.
# Usage: bin/ci-orchestrator-merge-test.sh
# Version: 1.1

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
CHECK="${ROOT_DIR}/bin/ci-orchestrator-merge.sh"
work="$(mktemp -d)"
server_pid=""
function cleanup() {
    if [[ -n "${server_pid}" ]]; then kill "${server_pid}" 2>/dev/null || true; fi
    rm -rf "${work}"
}
trap cleanup EXIT

# claude_yaml <file> [<merge-on-approval>]: a claude.yaml calling claude-agent.yaml, with the input when given
function claude_yaml() {
    mkdir -p "$(dirname "$1")"
    {
        printf '%s\n' 'name: Claude agent' 'on:' '  issues:' 'jobs:' '  claude:' \
            '    uses: pc-dae-gitops/mac-k8s/.github/workflows/claude-agent.yaml@main'
        if [[ -n "${2:-}" ]]; then printf '%s\n' '    with:' "      merge-on-approval: $2"; fi
    } > "$1"
}

# The other repositories' claude.yaml on main: example/off passes merge-on-approval: false, example/on doesn't
raw="${work}/raw"
claude_yaml "${raw}/example/off/main/.github/workflows/claude.yaml" false
claude_yaml "${raw}/example/on/main/.github/workflows/claude.yaml"
port="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
python3 -I -m http.server --bind 127.0.0.1 --directory "${raw}" "${port}" > "${work}/server.log" 2>&1 &
server_pid=$!
for _ in $(seq 50); do
    curl -s -o /dev/null "http://127.0.0.1:${port}/" && break
    sleep 0.1
done

# apps <name> <dryRun> <repositories YAML, one "- repo: ..." entry per line, with ", merge: true" where set>
#   MERGE_WAIT, when set, is its config.mergeWaitMinutes
function apps() {
    {
        cat <<APPS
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
              config:
APPS
        if [[ "$2" != "unset" ]]; then echo "                dryRun: $2"; fi
        if [[ -n "${MERGE_WAIT:-}" ]]; then echo "                mergeWaitMinutes: ${MERGE_WAIT}"; fi
        echo "                repositories:"
        while IFS= read -r line; do echo "                  ${line}"; done <<<"$3"
    } > "${work}/$1.yaml"
    echo "${work}/$1.yaml"
}

failures=0
# expect <pass|fail> <description> <self merge-on-approval, "" for unset> <apps.yaml>...
function expect() {
    local want="$1" description="$2" self="$3" got=pass
    shift 3
    claude_yaml "${work}/self/claude.yaml" "${self}"
    if ! CLAUDE_YAML_BASE_URL="http://127.0.0.1:${port}" SELF_REPO=example/self \
        SELF_CLAUDE_YAML="${work}/self/claude.yaml" "${CHECK}" "$@" > "${work}/out" 2>&1; then
        got=fail
    fi
    if [[ "${got}" != "${want}" ]]; then
        echo "FAIL: ${description}: expected ${want}, got ${got}" >&2
        sed 's/^/    /' "${work}/out" >&2
        failures=$((failures + 1))
    fi
}

off_merge='{repo: example/off, namespace: claude-off, merge: true}'
on_merge='{repo: example/on, namespace: claude-on, merge: true}'
on='{repo: example/on, namespace: claude-on}'
self_merge='{repo: example/self, namespace: claude-self, merge: true}'
self='{repo: example/self, namespace: claude-self}'

expect pass "merge: true where merge-on-approval is false, in both clusters" false \
    "$(apps a false "- ${off_merge}
- ${self_merge}
- ${on}")" "$(apps b false "- ${off_merge}
- ${self_merge}
- ${on}")"
expect pass "no merges, the merge job on everywhere" "" "$(apps a unset "- ${on}
- ${self}")"
expect pass "no orchestrator app" "" "$(printf '%s\n' 'spec:' '  defaultValues:' '    apps: []' > "${work}/none.yaml"
    echo "${work}/none.yaml")"
expect fail "merge: true where merge-on-approval isn't false" "" "$(apps a false "- ${on_merge}")"
expect fail "this repository with merge: true, its merge job still on" "" "$(apps a false "- ${self_merge}")"
expect fail "this repository with merge: true, merge-on-approval true" true "$(apps a false "- ${self_merge}")"
expect fail "merge differs between the clusters" false "$(apps a false "- ${off_merge}
- ${self_merge}")" "$(apps b false "- {repo: example/off, namespace: claude-off}
- ${self_merge}")"
expect fail "merge: true in dry run" false "$(apps a true "- ${self_merge}")"
expect fail "merge: true with dryRun unset, the chart's default, true" false "$(apps a unset "- ${self_merge}")"
expect fail "this repository's merge job off, but no merge: true" false "$(apps a false "- ${self}")"
expect fail "this repository's merge job off, and no orchestrator lists it" false "$(apps a false "- ${on}")"
expect fail "another repository's claude.yaml can't be read" "" "$(apps a false "- {repo: example/missing, namespace: m}")"
# Another repository that has switched its merge job off first only warns, its pull requests wait for merge: true
expect pass "another repository's merge job off before merge: true" "" "$(apps a false "- {repo: example/off, namespace: o}")"

# config.mergeWaitMinutes, issue #320
expect pass "mergeWaitMinutes 240 in both clusters" false "$(MERGE_WAIT=240 apps a false "- ${self_merge}")" \
    "$(MERGE_WAIT=240 apps b false "- ${self_merge}")"
expect pass "mergeWaitMinutes 60 in one cluster, unset, the chart's 60, in the other" false \
    "$(MERGE_WAIT=60 apps a false "- ${self_merge}")" "$(apps b false "- ${self_merge}")"
expect fail "mergeWaitMinutes differs between the clusters" false "$(MERGE_WAIT=240 apps a false "- ${self_merge}")" \
    "$(apps b false "- ${self_merge}")"
expect fail "mergeWaitMinutes below 60" false "$(MERGE_WAIT=30 apps a false "- ${self_merge}")"
expect fail "mergeWaitMinutes not a whole number" false "$(MERGE_WAIT='"4h"' apps a false "- ${self_merge}")"

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} test(s) failed" >&2
    exit 1
fi
echo "bin/ci-orchestrator-merge.sh tests passed"
