#!/usr/bin/env bash

# Checks that every arc-runners chart release's runnerScaleSetName is unique across the clusters' apps.yaml files,
# including the apps a cluster has commented out, restored as bin/ci-apps-restored.sh restores them. GitHub registers
# a runner scale set by name, so two clusters' scale sets with the same name would take each other's jobs, e.g. the
# kind cluster's claude-<owner>-<repository> and the EKS cluster's aws-claude-<owner>-<repository>, which a
# repository's CLAUDE_AGENT_RUNNER Actions variable chooses between.
# Needs yq and jq.
# Usage: bin/ci-runner-scale-sets.sh [<apps.yaml>...]
#   Default: local-cluster/apps/inputs/apps.yaml and target-cluster/apps/inputs/apps.yaml.
# Version: 1.0

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"

if [[ $# -gt 0 ]]; then
    apps_files=("$@")
else
    apps_files=("${ROOT_DIR}/local-cluster/apps/inputs/apps.yaml" "${ROOT_DIR}/target-cluster/apps/inputs/apps.yaml")
fi

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# <apps.yaml>'s scale set names, one "<name> <apps.yaml>: <app>" line each, its commented out apps restored
for apps in "${apps_files[@]}"; do
    awk '/^    apps: \[\]$/ {next} /^#    apps:$/ {on = 1} on && /^#/ {sub(/^#/, "")} {print}' "${apps}" \
        > "${work}/apps.yaml"
    yq -o=json '.' "${work}/apps.yaml" | jq -r '(.spec.defaultValues.apps // [])[] | .name as $app |
        (.releases // [])[] | select(.chart == "./local-cluster/apps/arc-runners/chart") |
        (.values.runnerScaleSetName // "") + " " + $app' |
        sed "s|^\([^ ]*\) |\1 ${apps}: |"
done > "${work}/names"

failures=0
# A release with no name starts with the space
while read -r where; do
    echo "FAIL: ${where} has no runnerScaleSetName" >&2
    failures=$((failures + 1))
done < <(grep '^ ' "${work}/names" || true)
for name in $(grep -v '^ ' "${work}/names" | awk '{print $1}' | sort | uniq -d); do
    echo "FAIL: runner scale set ${name} is in more than one app, a name may only be registered once:" >&2
    awk -v name="${name}" '$1 == name {$1 = "   "; print}' "${work}/names" >&2
    failures=$((failures + 1))
done

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} runner scale set check(s) failed" >&2
    exit 1
fi
echo "runner scale set checks passed, $(grep -c . "${work}/names") scale set(s) in ${#apps_files[@]} apps.yaml file(s)"
