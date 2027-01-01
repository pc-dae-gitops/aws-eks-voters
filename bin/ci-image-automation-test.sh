#!/usr/bin/env bash

# Tests bin/ci-image-automation.sh on copies of this repository's image-automation.yaml and apps.yaml files: they pass,
# and a change that breaks the automation fails, e.g. a pin without its marker, a marker naming no policy, a pin outside
# its policy's major version or a pre-release pin, a voters image's tag with another image's marker or none, a marker on
# the voters apps' shared votersImageTag, a policy not named after its image, a policy that takes pre-releases or any major version, an automation
# that pushes to another branch or with another App's secret, and, with Flux's own setters, an apps.yaml the automation
# would reformat.
# Needs yq, jq, git and go, and the network for the setters' cases, which clone fluxcd/image-automation-controller once.
# Usage: bin/ci-image-automation-test.sh
# Version: 1.3

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
CHECK="${ROOT_DIR}/bin/ci-image-automation.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

failures=0
# expect <pass|fail> <description> <args>...
function expect() {
    local want="$1" name="$2" got
    shift 2
    if "${CHECK}" "$@" > "${work}/out" 2>&1; then got=pass; else got=fail; fi
    if [[ "${got}" == "${want}" ]]; then
        echo "ok: ${name}"
    else
        echo "FAIL: ${name}: expected ${want}, got ${got}" >&2
        sed 's/^/    /' "${work}/out" >&2
        failures=$((failures + 1))
    fi
}

# fixture <name> [<sed script for the automation> [<sed script for local.yaml>]]: copies of the repository's files in
# ${work}/<name>, edited, prints the check's arguments
function fixture() {
    local dir="${work}/$1"
    mkdir -p "${dir}/flux"
    cp "${ROOT_DIR}/local-cluster/flux/cluster-config.yaml" "${dir}/flux/"
    sed -e "${2:-}" "${ROOT_DIR}/local-cluster/flux/image-automation.yaml" > "${dir}/flux/image-automation.yaml"
    sed -e "${3:-}" "${ROOT_DIR}/local-cluster/apps/inputs/apps.yaml" > "${dir}/local.yaml"
    cp "${ROOT_DIR}/target-cluster/apps/inputs/apps.yaml" "${dir}/target.yaml"
    echo --automation "${dir}/flux/image-automation.yaml" "${dir}/local.yaml" "${dir}/target.yaml"
}

# shellcheck disable=SC2046,SC2016 # fixture prints the arguments, none has spaces, and the sed scripts have no variables
{
expect pass "the repository's files" --offline $(fixture ok)
expect fail "a runnerImage without its marker" --offline \
    $(fixture no-marker '' '0,/runnerImage:/s| # {"$imagepolicy": "flux-system:arc-runner"}||')
expect fail "a votersApiImageTag whose marker isn't :tag" --offline \
    $(fixture whole-marker '' 's|flux-system:voters-api:tag|flux-system:voters-api|')
expect fail "a votersSimApiImageTag without its marker" --offline \
    $(fixture voters-no-marker '' 's| # {"$imagepolicy": "flux-system:voters-sim-api:tag"}||')
expect fail "a votersMcpImageTag without its marker" --offline \
    $(fixture mcp-no-marker '' 's| # {"$imagepolicy": "flux-system:voters-mcp:tag"}||')
expect fail "a votersMcpImageTag whose policy isn't in the file" --offline \
    $(fixture mcp-no-policy 's|name: voters-mcp$|name: voters-mcp-old|')
expect fail "a votersDbImageTag with another image's marker" --offline \
    $(fixture voters-other-marker '' 's|flux-system:voters-db:tag|flux-system:voters-loader:tag|')
expect fail "a votersImageTag with a marker, which would move every voters image" --offline \
    $(fixture shared-marker '' 's|^\(          votersImageTag: "[0-9.]*"\)$|\1 # {"$imagepolicy": "flux-system:voters-api:tag"}|')
expect fail "a policy that isn't named after its image" --offline \
    $(fixture misnamed 's|image: docker.io/paulcarltondae/voters-loader|image: docker.io/paulcarltondae/voters-db|')
expect fail "a marker naming a policy that isn't in the file" --offline \
    $(fixture unknown-policy '' 's|flux-system:claude-orchestrator:tag|flux-system:orchestrator:tag|')
expect fail "a votersApiImageTag in the next major version" --offline \
    $(fixture next-major '' 's|votersApiImageTag: "[0-9.]*"|votersApiImageTag: "2.0.0"|')
expect fail "a pre-release imageTag" --offline \
    $(fixture pre-release '' 's|imageTag: "\([0-9.]*\)"|imageTag: "\1-rc.1"|')
expect fail "a runnerImage that isn't the ImageRepository's image" --offline \
    $(fixture other-image '' 's|runnerImage: docker.io/paulcarltondae/|runnerImage: paulcarltondae/|')
expect fail "a policy whose range takes any major version" --offline \
    $(fixture any-major 's|range: "1.x"|range: ">=1.0.0"|')
expect fail "a policy without the x.y.z filterTags" --offline \
    $(fixture no-filter "/filterTags:/,/pattern:/d")
expect fail "a policy the automation's policySelector doesn't select" --offline \
    $(fixture unselected '0,/^    image-automation: aws-eks-voters$/{/^    image-automation: aws-eks-voters$/d}')
expect fail "an automation that pushes to another branch" --offline \
    $(fixture push-branch 's|^      branch: main$|      branch: flux/image-updates|')
expect fail "an automation that pushes with the alerts App's secret" --offline \
    $(fixture alerts-app '/secretRef:/{n;s|github-image-automation|github-alerts|}')
expect fail "an ExternalSecret that reads another Vault key" --offline \
    $(fixture other-key 's|^        key: github-image-automation$|        key: github-alerts|')
expect fail "a policy no pin uses" --offline \
    $(fixture unused '' 's| # {"$imagepolicy": "flux-system:claude-orchestrator:tag"}||')

# Flux's own setters, image-automation-controller cloned once
export IAC_DIR="${work}/image-automation-controller"
expect pass "the repository's files, with Flux's setters" $(fixture setters-ok)
expect fail "a blank line, which Flux's setters remove" $(fixture blank-line '' '0,/^      - name: nr-agent$/s||\n      - name: nr-agent|')
expect fail "two spaces before a comment, which Flux's setters make one" \
    $(fixture two-spaces '' '0,/^\(              minRunners: 0\) # /s||\1  # |')
}

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} bin/ci-image-automation.sh test(s) failed" >&2
    exit 1
fi
echo "bin/ci-image-automation.sh tests passed"
