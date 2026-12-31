#!/usr/bin/env bash

# Works out what a change affects, for the CI workflow, .github/workflows/ci.yaml. Prints name=value lines, true or
# false, for $GITHUB_OUTPUT:
#   yaml        YAML files under local-cluster, target-cluster and resources, or .yamllint.yaml
#   apps        the clusters' apps, apps/inputs/apps.yaml, the cluster-config.yaml their variables come from, or
#               local-cluster/flux/eks-config.yaml, whose claude_agent_namespaces bin/ci-apps.sh checks, or the apps'
#               deploy scripts, bin/apps/, which bin/ci-apps.sh checks with shellcheck, or Flux image automation,
#               local-cluster/flux/image-automation.yaml and bin/ci-image-automation/, which bin/ci-image-automation.sh
#               checks with the apps' pins
#   workflows   .github/workflows, .github/actions, .github/actionlint.yaml and bin/ci-runs-on, the runs-on test
#   markdown    Markdown files, or .markdownlint-cli2.yaml
#   ci_scripts  bin/ci-*.sh
#   envrc       .envrc, which bin/ci-envrc-test.sh checks puts mac-k8s's bin first on PATH
# A change to the CI scripts or workflow runs every check.
# Usage: bin/ci-changes.sh <base commit> [<head commit>]
# Version: 1.4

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
echo "apps=$(check '^(((local-cluster|target-cluster)/(apps/inputs/apps|flux/cluster-config)|local-cluster/flux/(eks-config|image-automation))\.yaml|bin/(apps|ci-image-automation)/.*)$')"
echo "workflows=$(check '^(\.github/(workflows/|actions/|actionlint\.yaml$)|bin/ci-runs-on/)')"
echo "markdown=$(check '(\.md|^\.markdownlint-cli2\.yaml)$')"
echo "ci_scripts=${ci}"
echo "envrc=$(check '^\.envrc$')"
