#!/usr/bin/env bash

# Checks the Claude orchestration server's events API is wired up end to end for the repositories that use it, so the
# scheduler, not the events themselves, starts their agent runs, within scheduler.maxRuns. See "Turning it on for a
# repository" in pc-dae-gitops/mac-k8s's images/claude-orchestrator/README.md. Issue #481: no repository had an
# eventsNamespace and no general runner set had orchestratorEvents, so every notify job fell back, every agent run
# started directly, five ran at once with maxRuns 3, and the node's memory went over KubeNodeMemoryHigh's 70%.
# For each claude-orchestrator app of each apps.yaml:
#  - each repository with an eventsNamespace in its config.repositories has an arc-runners chart release in an app of
#    that namespace, in the same apps.yaml, whose githubConfigUrl is https://github.com/<repository>, with
#    orchestratorEvents.enabled true and an orchestratorEvents.url of the server's Service,
#    http://claude-orchestrator.<the app's namespace>.svc[.cluster.local]:8080. Otherwise its events are refused, or
#    never sent, and its agent runs directly.
# And for every arc-runners chart release with orchestratorEvents.enabled true:
#  - a claude-orchestrator app in the same apps.yaml names its namespace as the eventsNamespace of the repository its
#    githubConfigUrl is for, as the server takes only that repository's events from it, and it isn't a Claude agent
#    runner set, a claude-* app, nor a CD one, a cd-* app: the notify job runs on the repository's general runners.
# And this repository's claude.yaml, SELF_CLAUDE_YAML:
#  - when a job that uses claude-agent.yaml passes notify-orchestrator: true, the workflow has a workflow_dispatch
#    trigger with the event, action, number, object-id, sender and activity inputs, the server starts the agent with,
#    and the kind cluster's orchestrator, LOCAL_APPS, lists SELF_REPO with an eventsNamespace, as notify runs on the kind
#    cluster's general runners unless RUNNER_PREFIX says otherwise.
# Needs yq.
# Usage: bin/ci-orchestrator-events.sh [<apps.yaml>...]
#   Default: local-cluster/apps/inputs/apps.yaml and target-cluster/apps/inputs/apps.yaml.
# Version: 1.0

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
SELF_REPO="${SELF_REPO:-pc-dae-gitops/aws-eks-voters}"
SELF_CLAUDE_YAML="${SELF_CLAUDE_YAML:-${ROOT_DIR}/.github/workflows/claude.yaml}"
LOCAL_APPS="${LOCAL_APPS:-${ROOT_DIR}/local-cluster/apps/inputs/apps.yaml}"
ORCHESTRATOR_APP="claude-orchestrator"
RUNNERS_CHART="./local-cluster/apps/arc-runners/chart"
DISPATCH_INPUTS=(event action number object-id sender activity)

if [[ $# -gt 0 ]]; then
    apps_files=("$@")
else
    apps_files=("${ROOT_DIR}/local-cluster/apps/inputs/apps.yaml" "${ROOT_DIR}/target-cluster/apps/inputs/apps.yaml")
fi

failures=0
function fail() {
    echo "FAIL: $*" >&2
    failures=$((failures + 1))
}

# runner_releases <apps.yaml>: one "<app> <namespace> <githubConfigUrl> <enabled> <url>" line per arc-runners release
function runner_releases() {
    C="${RUNNERS_CHART}" yq -r '.spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select(.chart == strenv(C)) | [$app.name, ($app.namespace // "-"), (.values.githubConfigUrl // "-"),
        ((.values.orchestratorEvents.enabled == true) | tostring), (.values.orchestratorEvents.url // "-")] |
        join(" ")' "$1"
}

# events_repos <apps.yaml>: one "<orchestrator namespace> <repo> <eventsNamespace>" line per repository with one
function events_repos() {
    A="${ORCHESTRATOR_APP}" yq -r '.spec.defaultValues.apps // [] | .[] | select(.name == strenv(A)) | . as $app |
        .releases // [] | .[] | .values.config.repositories // [] | .[] | select((.eventsNamespace // "") != "") |
        [($app.namespace // "-"), .repo, .eventsNamespace] | join(" ")' "$1"
}

checked=0
for apps in "${apps_files[@]}"; do
    releases="$(runner_releases "${apps}")"
    repos="$(events_repos "${apps}")"
    while read -r server_ns repo events_ns; do
        [[ -z "${repo}" ]] && continue
        where="${apps}: ${ORCHESTRATOR_APP}'s ${repo} eventsNamespace ${events_ns}"
        url_re="^http://${ORCHESTRATOR_APP}\.${server_ns}\.svc(\.cluster\.local)?:8080/?$"
        found=""
        while read -r app ns config_url enabled url; do
            [[ "${ns}" == "${events_ns}" && "${config_url%/}" == "https://github.com/${repo}" ]] || continue
            found="${app}"
            if [[ "${enabled}" != "true" ]]; then
                fail "${where}: ${app}'s runners don't turn on orchestratorEvents, so notify has no events API URL or" \
                    "token and the agent runs directly"
            elif ! [[ "${url}" =~ ${url_re} ]]; then
                fail "${where}: ${app}'s orchestratorEvents.url is ${url}, not the server's Service," \
                    "http://${ORCHESTRATOR_APP}.${server_ns}.svc:8080"
            else
                checked=$((checked + 1))
                echo "${where}: ${app}'s runners send its events to ${url}"
            fi
        done <<<"${releases}"
        if [[ -z "${found}" ]]; then
            fail "${where}: no arc-runners release in that namespace is for https://github.com/${repo}, so nothing" \
                "sends its events"
        fi
    done <<<"${repos}"
    while read -r app ns config_url enabled url; do
        [[ -z "${app}" || "${enabled}" != "true" ]] && continue
        where="${apps}: ${app}'s orchestratorEvents"
        if [[ "${app}" == claude-* || "${app}" == cd-* ]]; then
            fail "${where}: only a repository's general runners send its events, not a Claude agent or CD runner set"
            continue
        fi
        repo="${config_url%/}"
        repo="${repo#https://github.com/}"
        if ! awk -v r="${repo}" -v n="${ns}" '$2 == r && $3 == n { found = 1 } END { exit !found }' <<<"${repos}"
        then
            fail "${where}: no ${ORCHESTRATOR_APP} here has ${repo} with eventsNamespace ${ns}, so the server refuses" \
                "its events and the agent runs directly"
        fi
    done <<<"${releases}"
done

# This repository's own claude.yaml
if [[ -f "${SELF_CLAUDE_YAML}" ]]; then
    notify="$(yq -r '.jobs // {} | .[] | select((.uses // "") | test("/claude-agent\.yaml@")) |
        ((.with // {})["notify-orchestrator"] == true) | tostring' "${SELF_CLAUDE_YAML}" | sort -u | paste -sd, -)"
    if [[ "${notify}" == *true* ]]; then
        for input in "${DISPATCH_INPUTS[@]}"; do
            # GitHub reads a bare on: key, which YAML 1.1 reads as true, yq as "on"
            if [[ "$(I="${input}" yq -r '.on.workflow_dispatch.inputs // {} | has(strenv(I))' \
                "${SELF_CLAUDE_YAML}")" != "true" ]]; then
                fail "${SELF_CLAUDE_YAML}: passes notify-orchestrator: true, but has no workflow_dispatch input" \
                    "${input}, so the server can't start the agent for the events it queues"
            fi
        done
        if [[ -f "${LOCAL_APPS}" ]] && ! events_repos "${LOCAL_APPS}" | awk -v r="${SELF_REPO}" \
            '$2 == r { found = 1 } END { exit !found }'; then
            fail "${SELF_CLAUDE_YAML}: passes notify-orchestrator: true, but ${LOCAL_APPS}'s ${ORCHESTRATOR_APP} has no" \
                "eventsNamespace for ${SELF_REPO}, so its events are refused and the agent runs directly"
        fi
        echo "${SELF_REPO}: claude.yaml passes notify-orchestrator: true, with the workflow_dispatch inputs"
    fi
fi

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} check(s) failed" >&2
    exit 1
fi
echo "Orchestrator events checked for ${checked} repositories"
