#!/usr/bin/env bash

# Checks the arc-runner image the clusters' runner scale sets use, the runnerImage of every arc-runners chart release in
# the clusters' apps.yaml files, including the apps a cluster has commented out, restored as
# bin/ci-runner-scale-sets.sh restores them:
#  - every release uses [<registry>/]paulcarltondae/arc-runner:<tag>, with the same <tag>, so every runner scale set,
#    on both clusters, runs the latest image pc-dae-gitops/mac-k8s's images/arc-runner publishes
#  - that tag is published on Docker Hub, docker.io/paulcarltondae/arc-runner, so no scale set's pods fail to pull it.
#    --offline skips this, it needs the network
# Needs yq, jq and curl.
# Usage: bin/ci-runner-image.sh [--offline] [<apps.yaml>...]
#   Default: local-cluster/apps/inputs/apps.yaml and target-cluster/apps/inputs/apps.yaml.
# Version: 1.0

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
DOCKER_HUB_TAGS="${DOCKER_HUB_TAGS:-https://hub.docker.com/v2/repositories/paulcarltondae/arc-runner/tags}"

offline=false
if [[ "${1:-}" == "--offline" ]]; then
    offline=true
    shift
fi
if [[ $# -gt 0 ]]; then
    apps_files=("$@")
else
    apps_files=("${ROOT_DIR}/local-cluster/apps/inputs/apps.yaml" "${ROOT_DIR}/target-cluster/apps/inputs/apps.yaml")
fi

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# One "<runnerImage> <apps.yaml>: <app>" line per arc-runners release, its commented out apps restored
for apps in "${apps_files[@]}"; do
    awk '/^    apps: \[\]$/ {next} /^#    apps:$/ {on = 1} on && /^#/ {sub(/^#/, "")} {print}' "${apps}" \
        > "${work}/apps.yaml"
    yq -o=json '.' "${work}/apps.yaml" | jq -r '(.spec.defaultValues.apps // [])[] | .name as $app |
        (.releases // [])[] | select(.chart == "./local-cluster/apps/arc-runners/chart") |
        (.values.runnerImage // "-") + " " + $app' |
        sed "s|^\([^ ]*\) |\1 ${apps}: |"
done > "${work}/images"

failures=0
while read -r image where; do
    if ! [[ "${image}" =~ ^([^/]+/)?paulcarltondae/arc-runner:[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo "FAIL: ${where} runnerImage ${image} isn't [<registry>/]paulcarltondae/arc-runner:<x.y.z>" >&2
        failures=$((failures + 1))
    fi
done < "${work}/images"

tags="$(awk '{print $1}' "${work}/images" | sed -n 's|.*paulcarltondae/arc-runner:||p' | sort -u)"
if [[ "$(grep -c . <<<"${tags}")" -gt 1 ]]; then
    echo "FAIL: the arc-runners releases use more than one arc-runner tag, use the latest for all of them:" >&2
    sed 's/^/    /' "${work}/images" >&2
    failures=$((failures + 1))
fi

if [[ "${offline}" == "false" ]]; then
    for tag in ${tags}; do
        status="$(curl -s -o /dev/null -w '%{http_code}' "${DOCKER_HUB_TAGS}/${tag}" || true)"
        if [[ "${status}" != "200" ]]; then
            echo "FAIL: paulcarltondae/arc-runner:${tag} isn't published on Docker Hub (HTTP ${status})" >&2
            failures=$((failures + 1))
        fi
    done
fi

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} runner image check(s) failed" >&2
    exit 1
fi
echo "runner image checks passed, arc-runner:${tags} in $(grep -c . "${work}/images") release(s)"
