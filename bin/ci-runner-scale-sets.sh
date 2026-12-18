#!/usr/bin/env bash

# Checks that every arc-runners chart release's runnerScaleSetName is unique across the clusters' apps.yaml files,
# including the apps a cluster has commented out, restored as bin/ci-apps-restored.sh restores them. GitHub registers
# a runner scale set by name, so two clusters' scale sets with the same name would take each other's jobs, e.g. the
# kind cluster's claude-<owner>-<repository> and the EKS cluster's aws-claude-<owner>-<repository>, which a
# repository's CLAUDE_AGENT_RUNNER Actions variable chooses between.
# With --prefix, also checks that every scale set in the first apps.yaml, the kind cluster's, has one named
# <prefix>-<name> in the second, the EKS cluster's: the RUNNER_PREFIX Actions variable makes every job, e.g. the
# alerts workflow's alert-issues job on <prefix>-<owner>-<repository>-runners, run on the prefixed scale set, and a job
# for one that doesn't exist waits until it times out.
# Needs yq and jq.
# Usage: bin/ci-runner-scale-sets.sh [--prefix <prefix> <kind apps.yaml> <EKS apps.yaml> | <apps.yaml>...]
#   Default: --prefix aws local-cluster/apps/inputs/apps.yaml target-cluster/apps/inputs/apps.yaml.
# Version: 1.1

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"

prefix=""
if [[ "${1:-}" == "--prefix" ]]; then
    prefix="${2:?usage: ${0} --prefix <prefix> <kind apps.yaml> <EKS apps.yaml>}"
    shift 2
    [[ $# -eq 2 ]] || { echo "usage: ${0} --prefix <prefix> <kind apps.yaml> <EKS apps.yaml>" >&2; exit 2; }
fi
if [[ $# -gt 0 ]]; then
    apps_files=("$@")
else
    prefix=aws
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
# Every kind scale set has a <prefix>- one on the EKS cluster
if [[ -n "${prefix}" ]]; then
    kind_names="$(grep -F " ${apps_files[0]}: " "${work}/names" | awk '$1 != "" {print $1}' | sort -u)"
    eks_names="$(grep -F " ${apps_files[1]}: " "${work}/names" | awk '$1 != "" {print $1}' | sort -u)"
    for name in ${kind_names}; do
        if ! grep -qxF "${prefix}-${name}" <<<"${eks_names}"; then
            echo "FAIL: runner scale set ${name} in ${apps_files[0]} has no ${prefix}-${name} in ${apps_files[1]}," \
                "jobs wait for it when RUNNER_PREFIX is ${prefix}" >&2
            failures=$((failures + 1))
        fi
    done
fi

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} runner scale set check(s) failed" >&2
    exit 1
fi
echo "runner scale set checks passed, $(grep -c . "${work}/names") scale set(s) in ${#apps_files[@]} apps.yaml file(s)"
