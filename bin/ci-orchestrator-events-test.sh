#!/usr/bin/env bash

# Tests bin/ci-orchestrator-events.sh offline, with sample apps.yaml and claude.yaml files: it passes when each
# repository's eventsNamespace has its general runners with orchestratorEvents on, at the server's Service, and fails
# when the runners don't turn it on, point elsewhere, or are for another repository, when runners turn it on without an
# eventsNamespace, or in a claude-* or cd-* app, and when this repository's claude.yaml passes notify-orchestrator:
# true without the workflow_dispatch inputs or an eventsNamespace on the kind cluster's orchestrator.
# Needs yq.
# Usage: bin/ci-orchestrator-events-test.sh
# Version: 1.0

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
CHECK="${ROOT_DIR}/bin/ci-orchestrator-events.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# apps <file> <eventsNamespace, or - for none> <runners' app name> <runners' namespace> <githubConfigUrl's repository>
#   <orchestratorEvents.enabled> <orchestratorEvents.url>
function apps() {
    local events=""
    if [[ "$2" != "-" ]]; then events="                    eventsNamespace: $2"; fi
    cat > "$1" <<APPS
apiVersion: fluxcd.controlplane.io/v1
kind: ResourceSetInputProvider
metadata:
  name: apps
spec:
  defaultValues:
    apps:
      - name: $3
        namespace: $4
        releases:
          - name: pc-dae
            chart: ./local-cluster/apps/arc-runners/chart
            values:
              githubConfigUrl: https://github.com/$5
              orchestratorEvents:
                enabled: $6
                url: $7
      - name: claude-orchestrator
        namespace: claude-orchestrator
        releases:
          - name: claude-orchestrator
            chart: ./local-cluster/apps/claude-orchestrator/chart
            values:
              config:
                repositories:
                  - repo: example/repo
                    namespace: claude-example-repo
$events
APPS
}

# claude_yaml <file> <notify-orchestrator> <workflow_dispatch inputs, space separated>
function claude_yaml() {
    {
        printf '%s\n' 'name: Claude agent' 'on:' '  issues:'
        if [[ -n "$3" ]]; then
            printf '%s\n' '  workflow_dispatch:' '    inputs:'
            for input in $3; do printf '%s\n' "      ${input}:" '        type: string'; done
        fi
        printf '%s\n' 'jobs:' '  claude:' '    uses: pc-dae-gitops/mac-k8s/.github/workflows/claude-agent.yaml@main' \
            '    with:' "      notify-orchestrator: $2"
    } > "$1"
}

url=http://claude-orchestrator.claude-orchestrator.svc:8080
all_inputs="event action number object-id sender activity"
claude_yaml "${work}/claude-on.yaml" true "${all_inputs}"
claude_yaml "${work}/claude-off.yaml" false ""
claude_yaml "${work}/claude-no-inputs.yaml" true "event number sender"
apps "${work}/good.yaml" arc-example-repo-runners example-repo-runners arc-example-repo-runners example/repo true "${url}"
apps "${work}/good-fqdn.yaml" arc-example-repo-runners example-repo-runners arc-example-repo-runners example/repo true \
    "http://claude-orchestrator.claude-orchestrator.svc.cluster.local:8080"
apps "${work}/off.yaml" arc-example-repo-runners example-repo-runners arc-example-repo-runners example/repo false "${url}"
apps "${work}/wrong-url.yaml" arc-example-repo-runners example-repo-runners arc-example-repo-runners example/repo true \
    http://elsewhere.default.svc:8080
apps "${work}/other-repo.yaml" arc-example-repo-runners example-repo-runners arc-example-repo-runners example/other \
    true "${url}"
apps "${work}/no-events-ns.yaml" - example-repo-runners arc-example-repo-runners example/repo true "${url}"
apps "${work}/claude-app.yaml" claude-example-repo claude-example-repo claude-example-repo example/repo true "${url}"
apps "${work}/none.yaml" - example-repo-runners arc-example-repo-runners example/repo false "${url}"

failures=0
# expect <pass|fail> <description> <claude.yaml> <apps.yaml>
function expect() {
    local result=pass
    if ! SELF_REPO=example/repo SELF_CLAUDE_YAML="$3" LOCAL_APPS="$4" "${CHECK}" "$4" > "${work}/out" 2>&1; then
        result=fail
    fi
    if [[ "${result}" == "$1" ]]; then
        echo "ok: $2"
    else
        echo "NOT OK: $2, expected ${1}, got ${result}:" >&2
        cat "${work}/out" >&2
        failures=$((failures + 1))
    fi
}

expect pass "runners send the repository's events to the server" "${work}/claude-on.yaml" "${work}/good.yaml"
expect pass "the server's Service by its full name" "${work}/claude-on.yaml" "${work}/good-fqdn.yaml"
expect pass "nothing turned on anywhere" "${work}/claude-off.yaml" "${work}/none.yaml"
expect fail "eventsNamespace, but its runners don't turn orchestratorEvents on" "${work}/claude-off.yaml" \
    "${work}/off.yaml"
expect fail "runners send events somewhere other than the server" "${work}/claude-off.yaml" "${work}/wrong-url.yaml"
expect fail "the eventsNamespace's runners are for another repository" "${work}/claude-off.yaml" \
    "${work}/other-repo.yaml"
expect fail "runners turn orchestratorEvents on without an eventsNamespace" "${work}/claude-off.yaml" \
    "${work}/no-events-ns.yaml"
expect fail "a Claude agent runner set turns orchestratorEvents on" "${work}/claude-off.yaml" "${work}/claude-app.yaml"
expect fail "claude.yaml passes notify-orchestrator without all the workflow_dispatch inputs" \
    "${work}/claude-no-inputs.yaml" "${work}/good.yaml"
expect fail "claude.yaml passes notify-orchestrator without an eventsNamespace" "${work}/claude-on.yaml" \
    "${work}/none.yaml"

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} test(s) failed" >&2
    exit 1
fi
echo "All bin/ci-orchestrator-events.sh tests passed"
