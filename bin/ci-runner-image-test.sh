#!/usr/bin/env bash

# Tests bin/ci-runner-image.sh on sample apps.yaml files, offline: it passes when every arc-runners release uses the
# same paulcarltondae/arc-runner tag, and fails when the tags differ, a release has no runnerImage or another image.
# Usage: bin/ci-runner-image-test.sh
# Version: 1.0

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# An apps.yaml with one arc-runners release per image given, "-" for no runnerImage, and a release of another chart
function apps() {
    local file="$1" i=0
    shift
    {
        echo "spec:"
        echo "  defaultValues:"
        echo "    apps:"
        for image in "$@"; do
            i=$((i + 1))
            echo "      - name: app${i}"
            echo "        releases:"
            echo "          arc-runners/r${i}:"
            echo "            chart: ./local-cluster/apps/arc-runners/chart"
            echo "            values:"
            echo "              runnerScaleSetName: r${i}"
            if [[ "${image}" != "-" ]]; then echo "              runnerImage: ${image}"; fi
            echo "          other/release:"
            echo "            chart: ./other/chart"
        done
    } > "${file}"
}

failures=0
function expect() {
    local want="$1" name="$2"
    shift 2
    if "${ROOT_DIR}/bin/ci-runner-image.sh" --offline "$@" > "${work}/out" 2>&1; then got=pass; else got=fail; fi
    if [[ "${got}" == "${want}" ]]; then
        echo "ok: ${name}"
    else
        echo "FAIL: ${name}: expected ${want}, got ${got}" >&2
        sed 's/^/    /' "${work}/out" >&2
        failures=$((failures + 1))
    fi
}

apps "${work}/same1.yaml" paulcarltondae/arc-runner:0.7.0 paulcarltondae/arc-runner:0.7.0
apps "${work}/same2.yaml" docker.io/paulcarltondae/arc-runner:0.7.0
expect pass "the same tag, with and without a registry, across files" "${work}/same1.yaml" "${work}/same2.yaml"

apps "${work}/old.yaml" docker.io/paulcarltondae/arc-runner:0.6.1
expect fail "different tags across files" "${work}/same1.yaml" "${work}/old.yaml"

apps "${work}/mixed.yaml" paulcarltondae/arc-runner:0.7.0 paulcarltondae/arc-runner:0.5.0
expect fail "different tags in one file" "${work}/mixed.yaml"

apps "${work}/none.yaml" paulcarltondae/arc-runner:0.7.0 -
expect fail "a release with no runnerImage" "${work}/none.yaml"

apps "${work}/other.yaml" example/runner:0.7.0
expect fail "another image" "${work}/other.yaml"

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} ci-runner-image.sh test(s) failed" >&2
    exit 1
fi
echo "ci-runner-image.sh tests passed"
