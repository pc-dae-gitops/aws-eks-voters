#!/usr/bin/env bash

# Tests bin/ci-orchestrator-image.sh on sample apps.yaml files, offline: it passes when every claude-orchestrator
# release pins the same x.y.z imageTag, and fails when the tags differ, a release has no imageTag, uses latest, or sets
# image. It also checks the Docker Hub lookup against a local stand-in for hub.docker.com, and the comparison with
# mac-k8s's chart's appVersion against a local Chart.yaml, and that with --base a tag behind it fails only when the
# change alters the pin, and otherwise warns and passes, #363.
# Needs python3, yq, jq, curl and git.
# Usage: bin/ci-orchestrator-image-test.sh
# Version: 1.2

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
CHECK="${ROOT_DIR}/bin/ci-orchestrator-image.sh"
work="$(mktemp -d)"
server_pid=""
function cleanup() {
    if [[ -n "${server_pid}" ]]; then kill "${server_pid}" 2>/dev/null || true; fi
    rm -rf "${work}"
}
trap cleanup EXIT

# apps <file> <imageTag|-> [<image>]: an apps.yaml with a claude-orchestrator release, "-" for no imageTag, and a
# release of another chart
function apps() {
    {
        printf '%s\n' 'spec:' '  defaultValues:' '    apps:' '      - name: claude-orchestrator' '        releases:' \
            '          - name: claude-orchestrator' '            chart: ./local-cluster/apps/claude-orchestrator/chart' \
            '            values:' '              storageClass: standard'
        if [[ "$2" != "-" ]]; then echo "              imageTag: \"$2\""; fi
        if [[ -n "${3:-}" ]]; then echo "              image: $3"; fi
        printf '%s\n' '      - name: other' '        releases:' '          - name: other' '            chart: ./other/chart' \
            '            values:' '              imageTag: latest'
    } > "${work}/$1"
    echo "${work}/$1"
}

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

local_apps="$(apps local.yaml 0.7.0)"
target_apps="$(apps target.yaml 0.7.0)"
expect pass "the same x.y.z tag in both files" --offline "${local_apps}" "${target_apps}"
expect fail "different tags across files" --offline "${local_apps}" "$(apps old.yaml 0.6.0)"
expect fail "a release with no imageTag, the chart's default, latest" --offline "$(apps none.yaml -)"
expect fail "imageTag latest" --offline "$(apps latest.yaml latest)"
expect fail "imageTag v0.7.0" --offline "$(apps v.yaml v0.7.0)"
expect fail "image set, which overrides imageTag" --offline \
    "$(apps image.yaml 0.7.0 localhost:5001/claude-orchestrator:0.7.0)"
printf '%s\n' 'spec:' '  defaultValues:' '    apps: []' > "${work}/empty.yaml"
expect pass "no claude-orchestrator app" --offline "${work}/empty.yaml"

# A commented out app list, as target-cluster's was before the EKS cluster existed, is restored and checked
apps commented-src.yaml latest > /dev/null
{
    printf '%s\n' 'spec:' '  defaultValues:' '    apps: []' '#    apps:'
    sed -n '4,$s/^/#/p' "${work}/commented-src.yaml"
} > "${work}/commented.yaml"
expect fail "a commented out app with imageTag latest" --offline "${work}/commented.yaml"
grep -q 'claude-orchestrator imageTag latest isn' "${work}/out" ||
    { echo "FAIL: the commented out app wasn't restored and checked" >&2; sed 's/^/    /' "${work}/out" >&2; failures=$((failures + 1)); }

# Docker Hub: a stand-in serving only the 0.7.0 tag
hub="${work}/hub"
mkdir -p "${hub}/tags"
echo '{}' > "${hub}/tags/0.7.0"
port="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
python3 -I -m http.server --bind 127.0.0.1 --directory "${hub}" "${port}" > "${work}/server.log" 2>&1 &
server_pid=$!
for _ in $(seq 50); do
    curl -s -o /dev/null "http://127.0.0.1:${port}/" && break
    sleep 0.1
done
export DOCKER_HUB_TAGS="http://127.0.0.1:${port}/tags"
echo '{}' > "${hub}/tags/0.10.0"
printf '%s\n' 'apiVersion: v2' 'name: claude-orchestrator' 'version: 0.7.0' 'appVersion: "0.7.0"' > "${hub}/Chart.yaml"
export CHART_YAML_URL="http://127.0.0.1:${port}/Chart.yaml"
expect pass "a tag published on Docker Hub, the chart's appVersion" "${local_apps}" "${target_apps}"
expect fail "a tag not yet published on Docker Hub" "$(apps new1.yaml 0.8.0)" "$(apps new2.yaml 0.8.0)"
expect pass "a tag newer than the chart's appVersion, 0.10.0 sorts after 0.7.0" "$(apps n1.yaml 0.10.0)" "$(apps n2.yaml 0.10.0)"
sed -i 's/^appVersion: .*/appVersion: "0.10.0"/' "${hub}/Chart.yaml"
expect fail "a tag older than the chart's appVersion, 0.7.0 before 0.10.0, #338" "${local_apps}" "${target_apps}"
grep -q 'older than mac-k8s' "${work}/out" ||
    { echo "FAIL: no message about the chart's appVersion" >&2; sed 's/^/    /' "${work}/out" >&2; failures=$((failures + 1)); }
expect pass "--offline skips the chart's appVersion" --offline "${local_apps}" "${target_apps}"

# --base: a git repository whose base commit pins 0.7.0, behind the chart's appVersion, 0.10.0
repo="${work}/repo"
mkdir -p "${repo}/local" "${repo}/target"
git -C "${repo}" init -q
git -C "${repo}" config user.email ci@example.com
git -C "${repo}" config user.name ci
cp "${local_apps}" "${repo}/local/apps.yaml"
cp "${target_apps}" "${repo}/target/apps.yaml"
echo docs > "${repo}/README.md"
git -C "${repo}" add -A
git -C "${repo}" commit -qm base
base_commit="$(git -C "${repo}" rev-parse HEAD)"
echo more >> "${repo}/README.md"
git -C "${repo}" commit -qam docs
expect pass "--base, a tag behind the chart's appVersion the change doesn't alter warns" --base "${base_commit}" \
    "${repo}/local/apps.yaml" "${repo}/target/apps.yaml"
grep -q '^::warning .*older than mac-k8s' "${work}/out" ||
    { echo "FAIL: no ::warning:: about the chart's appVersion" >&2; sed 's/^/    /' "${work}/out" >&2; failures=$((failures + 1)); }
expect fail "without --base, a tag behind the chart's appVersion fails" \
    "${repo}/local/apps.yaml" "${repo}/target/apps.yaml"
expect fail "--base that isn't a commit counts as a change" --base 0000000000000000000000000000000000000000 \
    "${repo}/local/apps.yaml" "${repo}/target/apps.yaml"
expect fail "--base without the apps.yaml counts as a change" --base "${base_commit}" \
    "${repo}/local/apps.yaml" "${repo}/target/apps.yaml" "$(apps outside.yaml 0.7.0)"
# A change raising the pin to the appVersion, 0.7.0 to 0.10.0, passes, and one lowering it behind again fails
apps n5.yaml 0.10.0 > /dev/null
cp "${work}/n5.yaml" "${repo}/local/apps.yaml"
cp "${work}/n5.yaml" "${repo}/target/apps.yaml"
git -C "${repo}" commit -qam raise
raised_commit="$(git -C "${repo}" rev-parse HEAD)"
expect pass "--base, a change raising the pin to the chart's appVersion" --base "${base_commit}" \
    "${repo}/local/apps.yaml" "${repo}/target/apps.yaml"
cp "${local_apps}" "${repo}/local/apps.yaml"
cp "${target_apps}" "${repo}/target/apps.yaml"
git -C "${repo}" commit -qam lower
expect fail "--base, a change setting the pin behind the chart's appVersion" --base "${raised_commit}" \
    "${repo}/local/apps.yaml" "${repo}/target/apps.yaml"
grep -q 'FAIL: imageTag 0.7.0 is older than mac-k8s' "${work}/out" ||
    { echo "FAIL: no failure about the chart's appVersion" >&2; sed 's/^/    /' "${work}/out" >&2; failures=$((failures + 1)); }
# The other checks stay strict with --base: an unpublished tag the change doesn't alter still fails
apps u.yaml 0.9.0 > /dev/null
cp "${work}/u.yaml" "${repo}/local/apps.yaml"
cp "${work}/u.yaml" "${repo}/target/apps.yaml"
git -C "${repo}" commit -qam unpublished
unpublished_commit="$(git -C "${repo}" rev-parse HEAD)"
echo more >> "${repo}/README.md"
git -C "${repo}" commit -qam docs2
expect fail "--base, an unpublished tag the change doesn't alter" --base "${unpublished_commit}" \
    "${repo}/local/apps.yaml" "${repo}/target/apps.yaml"
grep -q "isn't published on Docker Hub" "${work}/out" ||
    { echo "FAIL: no failure about Docker Hub" >&2; sed 's/^/    /' "${work}/out" >&2; failures=$((failures + 1)); }

export CHART_YAML_URL="http://127.0.0.1:${port}/missing/Chart.yaml"
expect fail "mac-k8s's chart can't be read" "$(apps n3.yaml 0.10.0)" "$(apps n4.yaml 0.10.0)"

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} ci-orchestrator-image.sh test(s) failed" >&2
    exit 1
fi
echo "ci-orchestrator-image.sh tests passed"
