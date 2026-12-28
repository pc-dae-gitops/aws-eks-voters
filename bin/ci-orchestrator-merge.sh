#!/usr/bin/env bash

# Checks the Claude orchestration server, the claude-orchestrator app, and the agent's merge job never both merge, and
# that a repository whose merge job is off has a server that merges for it. See "Switching a repository's merges over"
# in pc-dae-gitops/mac-k8s's images/claude-orchestrator/README.md.
#  - A repository with merge: true in a claude-orchestrator app's config.repositories passes merge-on-approval: false to
#    mac-k8s's claude-agent.yaml in its .github/workflows/claude.yaml, on its default branch, main. Otherwise an
#    approval starts both the merge job and the server's merge.
#  - Its merge setting is the same in every cluster's orchestrator, as either cluster's server may manage it, chosen by
#    RUNNER_PREFIX.
#  - A server with a repository set to merge: true has dryRun: false, as a dry run merges nothing.
#  - This repository, SELF_REPO, read from the checkout's own claude.yaml, so a pull request's change counts: when it
#    passes merge-on-approval: false, it has merge: true. Otherwise its approved pull requests wait forever. Another
#    repository that passes it without merge: true is only a warning, as it switches over first, see the README.
#  - Its config.mergeWaitMinutes, how long it waits for an approved commit's runs before giving up on the merge, is,
#    when set, a whole number of at least 60, the chart's default, and the same in every cluster's orchestrator, unset
#    counting as 60. Issue #320: at 60, merges gave up while runs were only queued for a runner.
# Needs yq and curl. Reads the other repositories' claude.yaml from CLAUDE_YAML_BASE_URL, default
# https://raw.githubusercontent.com, at <base>/<owner>/<repository>/main/.github/workflows/claude.yaml, so they must be
# public.
# Usage: bin/ci-orchestrator-merge.sh [<apps.yaml>...]
#   Default: local-cluster/apps/inputs/apps.yaml and target-cluster/apps/inputs/apps.yaml.
# Version: 1.1

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
CLAUDE_YAML_BASE_URL="${CLAUDE_YAML_BASE_URL:-https://raw.githubusercontent.com}"
SELF_REPO="${SELF_REPO:-pc-dae-gitops/aws-eks-voters}"
SELF_CLAUDE_YAML="${SELF_CLAUDE_YAML:-${ROOT_DIR}/.github/workflows/claude.yaml}"
ORCHESTRATOR_APP="claude-orchestrator"

if [[ $# -gt 0 ]]; then
    apps_files=("$@")
else
    apps_files=("${ROOT_DIR}/local-cluster/apps/inputs/apps.yaml" "${ROOT_DIR}/target-cluster/apps/inputs/apps.yaml")
fi

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

failures=0
function fail() {
    echo "FAIL: $*" >&2
    failures=$((failures + 1))
}

# merge_on_approval <claude.yaml>: prints the merge-on-approval its claude-agent.yaml jobs pass, true when they don't,
# the input's default, or none when no job uses claude-agent.yaml
function merge_on_approval() {
    local value
    # Only false turns the merge job off, anything else, e.g. unset, is the input's default, true. Not "// true", yq's
    # alternative operator replaces false too
    value="$(yq -r '.jobs // {} | .[] | select((.uses // "") | test("/claude-agent\.yaml@")) |
        ((.with // {})["merge-on-approval"] != false) | tostring' "$1")" || return 1
    value="$(sed '/^$/d' <<<"${value}" | sort -u | paste -sd, -)"
    echo "${value:-none}"
}

# claude_yaml <repo>: prints the path of the repository's claude.yaml, fetching another repository's from main
function claude_yaml() {
    local file
    if [[ "$1" == "${SELF_REPO}" ]]; then
        echo "${SELF_CLAUDE_YAML}"
        return
    fi
    file="${work}/${1//\//_}.yaml"
    if [[ ! -f "${file}" ]]; then
        curl -fsSL "${CLAUDE_YAML_BASE_URL}/$1/main/.github/workflows/claude.yaml" -o "${file}" || return 1
    fi
    echo "${file}"
}

# One "<apps.yaml> <repo> <merge>" line per repository of each cluster's orchestrator
: > "${work}/repos"
# One "<apps.yaml> <mergeWaitMinutes>" line per cluster's orchestrator
: > "${work}/waits"
for apps in "${apps_files[@]}"; do
    count="$(APP="${ORCHESTRATOR_APP}" yq '[.spec.defaultValues.apps // [] | .[] | select(.name == strenv(APP))] |
        length' "${apps}")"
    [[ "${count}" -eq 0 ]] && continue
    dry_run="$(APP="${ORCHESTRATOR_APP}" yq -r '[.spec.defaultValues.apps[] | select(.name == strenv(APP)) |
        .releases[]?.values.config.dryRun] | .[0] | tostring' "${apps}")"
    # Unset is the chart's default, true. Not "// true" above, yq's alternative operator replaces false too
    if [[ "${dry_run}" == "null" || -z "${dry_run}" ]]; then dry_run=true; fi
    merge_wait="$(APP="${ORCHESTRATOR_APP}" yq -r '[.spec.defaultValues.apps[] | select(.name == strenv(APP)) |
        .releases[]?.values.config.mergeWaitMinutes] | .[0] | tostring' "${apps}")"
    if [[ "${merge_wait}" == "null" || -z "${merge_wait}" ]]; then
        merge_wait=60
    elif ! [[ "${merge_wait}" =~ ^[0-9]+$ ]] || [[ "${merge_wait}" -lt 60 ]]; then
        fail "${apps}: ${ORCHESTRATOR_APP}'s config.mergeWaitMinutes is ${merge_wait}, not a whole number of at least" \
            "60, the chart's default, so merges would give up sooner, issue #320"
    fi
    echo "${apps} ${merge_wait}" >> "${work}/waits"
    while read -r repo merge; do
        [[ -z "${repo}" ]] && continue
        if [[ "${merge}" == "true" && "${dry_run}" != "false" ]]; then
            fail "${apps}: ${ORCHESTRATOR_APP} has ${repo} with merge: true, but dryRun: ${dry_run}, so nothing merges" \
                "its pull requests"
        fi
        echo "${apps} ${repo} ${merge}" >> "${work}/repos"
    done < <(APP="${ORCHESTRATOR_APP}" yq -r '[.spec.defaultValues.apps[] | select(.name == strenv(APP)) |
        .releases[]?.values.config.repositories // [] | .[]] | .[] | .repo + " " + ((.merge == true) | tostring)' \
        "${apps}")
done

waits="$(awk '{ print $2 }' "${work}/waits" | sort -u | paste -sd, -)"
if [[ "${waits}" == *,* ]]; then
    fail "config.mergeWaitMinutes differs between the clusters' ${ORCHESTRATOR_APP} apps, ${waits}, set it the same" \
        "in each, as RUNNER_PREFIX chooses which server merges a repository's pull requests"
elif [[ -n "${waits}" ]]; then
    echo "mergeWaitMinutes ${waits}"
fi

checked=0
while read -r repo; do
    [[ -z "${repo}" ]] && continue
    merges="$(REPO="${repo}" awk '$2 == ENVIRON["REPO"] { print $3 }' "${work}/repos" | sort -u | paste -sd, -)"
    if [[ "${merges}" == *,* ]]; then
        fail "${repo}'s merge differs between the clusters' ${ORCHESTRATOR_APP} apps, set it the same in each, as" \
            "RUNNER_PREFIX chooses which server manages it"
        continue
    fi
    if ! file="$(claude_yaml "${repo}")" || [[ ! -s "${file}" ]]; then
        fail "${repo}: can't read its .github/workflows/claude.yaml on main from ${CLAUDE_YAML_BASE_URL}"
        continue
    fi
    if ! on_approval="$(merge_on_approval "${file}")"; then
        fail "${repo}: its .github/workflows/claude.yaml isn't valid YAML"
        continue
    fi
    checked=$((checked + 1))
    if [[ "${merges}" == "true" && "${on_approval}" != "false" ]]; then
        fail "${repo} has merge: true, but its claude.yaml's merge-on-approval is ${on_approval}, not false, so" \
            "the merge job and the server would both merge. Merge merge-on-approval: false there first"
    elif [[ "${merges}" != "true" && "${on_approval}" == "false" ]]; then
        if [[ "${repo}" == "${SELF_REPO}" ]]; then
            fail "${repo}'s claude.yaml passes merge-on-approval: false, but no ${ORCHESTRATOR_APP} has merge: true" \
                "for it, so nothing would merge its approved pull requests"
        else
            echo "WARNING: ${repo}'s claude.yaml passes merge-on-approval: false, but merge isn't true here yet, its" \
                "approved pull requests wait until it is" >&2
        fi
    fi
    echo "${repo}: merge ${merges}, merge-on-approval ${on_approval}"
done < <(awk '{ print $2 }' "${work}/repos" | sort -u)

# This repository's own claude.yaml, when it passes merge-on-approval: false but no orchestrator lists it
if ! grep -q " ${SELF_REPO} " "${work}/repos" && [[ -f "${SELF_CLAUDE_YAML}" ]] &&
    [[ "$(merge_on_approval "${SELF_CLAUDE_YAML}")" == "false" ]]; then
    fail "${SELF_REPO}'s claude.yaml passes merge-on-approval: false, but no ${ORCHESTRATOR_APP} lists it with" \
        "merge: true, so nothing would merge its approved pull requests"
fi

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} check(s) failed" >&2
    exit 1
fi
echo "Orchestrator merges checked for ${checked} repositories"
