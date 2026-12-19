#!/usr/bin/env bash

# Works out what a change affects, for the CI workflow, .github/workflows/ci.yaml. Prints name=value lines, true or
# false, for $GITHUB_OUTPUT:
#   yaml        YAML files under local-cluster, target-cluster and resources, or .yamllint.yaml
#   apps        the clusters' apps, apps/inputs/apps.yaml, or the cluster-config.yaml their variables come from, or the
#               kind cluster's configuration, resources/kind.yaml, resources/kind-extras or .envrc's KIND_EXTRAS, which
#               bin/ci-kind-config.sh and bin/ci-local-memory.sh check
#   workflows   .github/workflows, .github/actions, .github/actionlint.yaml and bin/ci-runs-on, the runs-on test
#   markdown    Markdown files, or .markdownlint-cli2.yaml
#   ci_scripts  bin/ci-*.sh
# A change to the CI scripts or workflow runs every check.
# Usage: bin/ci-changes.sh <base commit> [<head commit>]
# Version: 1.1

set -euo pipefail

BASE="${1:?usage: ${0} <base commit> [<head commit>]}"
HEAD="${2:-HEAD}"

# A new branch's push has an all zero base, or a base that isn't in the clone: check everything
if [[ "${BASE}" =~ ^0+$ ]] || ! git cat-file -e "${BASE}^{commit}" 2>/dev/null; then
    files="$(git ls-files)"
else
    files="$(git diff --name-only "${BASE}" "${HEAD}")"
fi

function changed() {
    if grep -Eq "$1" <<<"${files}"; then echo true; else echo false; fi
}

ci="$(changed '^(bin/ci-[^/]*\.sh|\.github/workflows/ci\.yaml)$')"
function check() {
    if [[ "${ci}" == "true" ]]; then echo true; else changed "$1"; fi
}

echo "yaml=$(check '^((local-cluster|target-cluster|resources)/.*\.ya?ml|\.yamllint\.yaml)$')"
echo "apps=$(check '^((local-cluster|target-cluster)/(apps/inputs/apps|flux/cluster-config)\.yaml|resources/kind\.yaml|resources/kind-extras/.*|\.envrc)$')"
echo "workflows=$(check '^(\.github/(workflows/|actions/|actionlint\.yaml$)|bin/ci-runs-on/)')"
echo "markdown=$(check '(\.md|^\.markdownlint-cli2\.yaml)$')"
echo "ci_scripts=${ci}"
