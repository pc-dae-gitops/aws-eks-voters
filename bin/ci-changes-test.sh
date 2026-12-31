#!/usr/bin/env bash

# Tests bin/ci-changes.sh on commits in a scratch git repository, checking its output for each kind of change.
# Usage: bin/ci-changes-test.sh
# Version: 1.4

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
CHANGES="${ROOT_DIR}/bin/ci-changes.sh"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
cd "${work}"
git init -q
git config user.email ci@example.com
git config user.name ci

failures=0
function commit() {
    for file in "$@"; do
        mkdir -p "$(dirname "${file}")"
        echo "${RANDOM}" >> "${file}"
    done
    git add -A
    git commit -qm change
    git rev-parse HEAD
}

# expect <base> <head> <expected output, one line per name=value>
function expect() {
    local got
    got="$("${CHANGES}" "$1" "$2")"
    if [[ "${got}" != "$3" ]]; then
        echo "FAIL: ${CHANGES} $1 $2" >&2
        diff <(echo "$3") <(echo "${got}") >&2 || true
        failures=$((failures + 1))
    fi
}

# outputs <yaml> <apps> <workflows> <markdown> <ci_scripts> [<envrc>]: envrc defaults to ci_scripts, as a change to the CI
# scripts runs every check
function outputs() {
    printf 'yaml=%s\napps=%s\nworkflows=%s\nmarkdown=%s\nci_scripts=%s\nenvrc=%s' "$1" "$2" "$3" "$4" "$5" "${6:-$5}"
}

base="$(commit resources/CA.cer)"
head="$(commit resources/CA.cer)"
expect "${base}" "${head}" "$(outputs false false false false false)"

base="${head}"
head="$(commit local-cluster/flux/flux.yaml)"
expect "${base}" "${head}" "$(outputs true false false false false)"

base="${head}"
head="$(commit resources/kind.yml)"
expect "${base}" "${head}" "$(outputs true false false false false)"

base="${head}"
head="$(commit .yamllint.yaml)"
expect "${base}" "${head}" "$(outputs true false false false false)"

base="${head}"
head="$(commit local-cluster/apps/inputs/apps.yaml)"
expect "${base}" "${head}" "$(outputs true true false false false)"

base="${head}"
head="$(commit target-cluster/apps/inputs/apps.yaml)"
expect "${base}" "${head}" "$(outputs true true false false false)"

base="${head}"
head="$(commit target-cluster/flux/cluster-config.yaml)"
expect "${base}" "${head}" "$(outputs true true false false false)"

# The EKS config's claude_agent_namespaces must match the EKS cluster's claude-* apps, bin/ci-apps.sh checks it
base="${head}"
head="$(commit local-cluster/flux/eks-config.yaml)"
expect "${base}" "${head}" "$(outputs true true false false false)"

# An app's deploy script, mac-k8s's deploy-apps.sh runs it, bin/ci-apps.sh checks it, pc-dae-gitops/mac-k8s#207
base="${head}"
head="$(commit bin/apps/example-post.sh)"
expect "${base}" "${head}" "$(outputs false true false false false)"

# Flux image automation, bin/ci-image-automation.sh checks it with the apps' pins, #409
base="${head}"
head="$(commit local-cluster/flux/image-automation.yaml)"
expect "${base}" "${head}" "$(outputs true true false false false)"

base="${head}"
head="$(commit bin/ci-image-automation/setters_test.go)"
expect "${base}" "${head}" "$(outputs false true false false false)"

# YAML outside the cluster folders isn't the Flux configuration
base="${head}"
head="$(commit other/config.yaml)"
expect "${base}" "${head}" "$(outputs false false false false false)"

base="${head}"
head="$(commit .github/workflows/claude.yaml)"
expect "${base}" "${head}" "$(outputs false false true false false)"

base="${head}"
head="$(commit bin/ci-runs-on/test.mjs)"
expect "${base}" "${head}" "$(outputs false false true false false)"

# .envrc, bin/ci-envrc-test.sh checks it puts mac-k8s's bin first on PATH, #397
base="${head}"
head="$(commit .envrc)"
expect "${base}" "${head}" "$(outputs false false false false false true)"
base="${head}"
head="$(commit README.md)"
expect "${base}" "${head}" "$(outputs false false false true false)"

base="${head}"
head="$(commit .markdownlint-cli2.yaml)"
expect "${base}" "${head}" "$(outputs false false false true false)"

base="${head}"
head="$(commit bin/ci-apps.sh)"
expect "${base}" "${head}" "$(outputs true true true true true)"

base="${head}"
head="$(commit .github/workflows/ci.yaml)"
expect "${base}" "${head}" "$(outputs true true true true true)"

# A new branch's push, with no base, checks everything in the repository
expect 0000000000000000000000000000000000000000 "${head}" "$(outputs true true true true true)"
expect 1111111111111111111111111111111111111111 "${head}" "$(outputs true true true true true)"

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} test(s) failed" >&2
    exit 1
fi
echo "bin/ci-changes.sh tests passed"
