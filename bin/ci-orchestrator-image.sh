#!/usr/bin/env bash

# Checks the Claude orchestration server's image, the imageTag of every claude-orchestrator chart release in the
# clusters' apps.yaml files, including the apps a cluster has commented out, restored as bin/ci-runner-image.sh
# restores them. mac-k8s's chart defaults imageTag to latest, which its CD moves only once a release is on Docker Hub,
# pc-dae-gitops/mac-k8s#153, so the configuration pins it, issue #296:
#  - every release sets imageTag to an x.y.z version, the same in every cluster's apps, and doesn't set image, which
#    would override it
#  - that tag is published on Docker Hub, docker.io/paulcarltondae/claude-orchestrator, so Flux never deploys an image
#    mac-k8s's CD hasn't pushed yet, which left claude-orchestrator-0 in ImagePullBackOff, #274 and #275.
#    --offline skips this, it needs the network
# Needs yq, jq and curl.
# Usage: bin/ci-orchestrator-image.sh [--offline] [<apps.yaml>...]
#   Default: local-cluster/apps/inputs/apps.yaml and target-cluster/apps/inputs/apps.yaml.
# Version: 1.0

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
DOCKER_HUB_TAGS="${DOCKER_HUB_TAGS:-https://hub.docker.com/v2/repositories/paulcarltondae/claude-orchestrator/tags}"
CHART="./local-cluster/apps/claude-orchestrator/chart"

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

# One "<imageTag> <image> <apps.yaml>: <app>" line per claude-orchestrator release, its commented out apps restored,
# "-" for an unset value
for apps in "${apps_files[@]}"; do
    awk '/^    apps: \[\]$/ {next} /^#    apps:$/ {on = 1} on && /^#/ {sub(/^#/, "")} {print}' "${apps}" \
        > "${work}/apps.yaml"
    yq -o=json '.' "${work}/apps.yaml" | CHART="${CHART}" jq -r '(.spec.defaultValues.apps // [])[] | .name as $app |
        (.releases // [] | if type == "object" then to_entries | map(.value) else . end)[] |
        select(.chart == env.CHART) |
        ((.values.imageTag // "-") | tostring) + " " + ((.values.image // "-") | tostring) + " " + $app' |
        sed "s|^\([^ ]* [^ ]*\) |\1 ${apps}: |"
done > "${work}/releases"

failures=0
function fail() {
    echo "FAIL: $*" >&2
    failures=$((failures + 1))
}

if [[ ! -s "${work}/releases" ]]; then
    echo "No claude-orchestrator releases, nothing to check"
    exit 0
fi

while read -r tag image where; do
    if ! [[ "${tag}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        fail "${where} imageTag ${tag} isn't an x.y.z release, pin a version mac-k8s's CD has published, not the" \
            "chart's default, latest"
    fi
    if [[ "${image}" != "-" && -n "${image}" ]]; then
        fail "${where} sets image ${image}, which overrides imageTag, set imageTag instead"
    fi
done < "${work}/releases"

tags="$(awk '{print $1}' "${work}/releases" | sort -u)"
if [[ "$(grep -c . <<<"${tags}")" -gt 1 ]]; then
    echo "FAIL: the claude-orchestrator releases use more than one imageTag, set the same in both clusters' apps:" >&2
    awk '{print $3, $4, "imageTag", $1}' "${work}/releases" | sed 's/^/    /' >&2
    failures=$((failures + 1))
fi

if [[ "${offline}" == "false" ]]; then
    for tag in ${tags}; do
        [[ "${tag}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
        status="$(curl -s -o /dev/null -w '%{http_code}' "${DOCKER_HUB_TAGS}/${tag}" || true)"
        if [[ "${status}" != "200" ]]; then
            fail "paulcarltondae/claude-orchestrator:${tag} isn't published on Docker Hub (HTTP ${status}), raise" \
                "imageTag only once mac-k8s's CD has pushed it"
        fi
    done
fi

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} orchestrator image check(s) failed" >&2
    exit 1
fi
echo "orchestrator image checks passed, claude-orchestrator:${tags} in $(grep -c . "${work}/releases") release(s)"
