#!/usr/bin/env bash

# Checks the Claude orchestration server's pinned image accepts the configuration mac-k8s's chart renders for it.
# Flux renders the claude-orchestrator chart from mac-k8s's main, but runs the image at the imageTag pinned here, so a
# chart change can send a config the pinned image rejects. Issue #320: mac-k8s#170's chart added config.actions.allowed
# and config.actions.kinds, the 0.8.0 server exited on "actions has unknown keys", and every Helm upgrade of the
# release failed and rolled back until the pin was raised to 0.10.0.
# For each claude-orchestrator release of each apps.yaml:
#  - renders mac-k8s's chart, at MAC_K8S_REF, default main, with the release's values, ${...} variables replaced by a
#    placeholder, and takes its ConfigMap's config.json
#  - finds the mac-k8s commit that released the imageTag, the first whose images/claude-orchestrator/VERSION is it
#  - loads that config with that commit's claude_orchestrator.config.load, as the server does when it starts
#  - when the chart renders a scheduler.json and that commit has claude_orchestrator/scheduler.py, parses it with its
#    parse_rules, as the server does when it rereads the file, and checks each scheduler value the release sets, e.g.
#    maxRuns, is the one the server reads. The server keeps its previous rules, not exits, when it rejects the file,
#    so a bad or dropped value would otherwise go unnoticed, issue #478
# Needs helm, yq, git and python3. Clones mac-k8s with its history unless MAC_K8S_DIR is set to a full clone.
# Usage: bin/ci-orchestrator-config.sh [<apps.yaml>...]
#   Default: local-cluster/apps/inputs/apps.yaml and target-cluster/apps/inputs/apps.yaml.
# Version: 1.1

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
MAC_K8S_REPO="${MAC_K8S_REPO:-https://github.com/pc-dae-gitops/mac-k8s.git}"
MAC_K8S_REF="${MAC_K8S_REF:-main}"
CHART="./local-cluster/apps/claude-orchestrator/chart"
IMAGE_DIR="images/claude-orchestrator"
APP="claude-orchestrator"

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

mac_k8s="${MAC_K8S_DIR:-}"
if [[ -z "${mac_k8s}" ]]; then
    mac_k8s="${work}/mac-k8s"
    git clone -q --branch "${MAC_K8S_REF}" "${MAC_K8S_REPO}" "${mac_k8s}"
fi
chart_dir="${work}/chart-src"
mkdir -p "${chart_dir}"
git -C "${mac_k8s}" archive "${MAC_K8S_REF}" "${CHART#./}" | tar -x -C "${chart_dir}"

# release_commit <version>: prints the mac-k8s commit that released the version, the first to set VERSION to it
function release_commit() {
    local commit
    while read -r commit; do
        if [[ "$(git -C "${mac_k8s}" show "${commit}:${IMAGE_DIR}/VERSION" 2>/dev/null | tr -d '[:space:]')" == "$1" ]]
        then
            echo "${commit}"
            return 0
        fi
    done < <(git -C "${mac_k8s}" log --reverse --format=%H "${MAC_K8S_REF}" -- "${IMAGE_DIR}/VERSION")
    return 1
}

checked=0
n=0
for apps in "${apps_files[@]}"; do
    count="$(A="${APP}" C="${CHART}" yq '[.spec.defaultValues.apps // [] | .[] | select(.name == strenv(A)) |
        .releases // [] | .[] | select(.chart == strenv(C))] | length' "${apps}")"
    for ((i = 0; i < count; i++)); do
        n=$((n + 1))
        values="${work}/values-${n}.yaml"
        A="${APP}" C="${CHART}" I="${i}" yq '[.spec.defaultValues.apps[] | select(.name == strenv(A)) | .releases // [] |
            .[] | select(.chart == strenv(C))] | .[env(I)].values // {}' "${apps}" |
            sed -E 's/\$\{[^}]*\}/placeholder/g' > "${values}"
        tag="$(yq -r '.imageTag // ""' "${values}")"
        where="${apps}: ${APP} imageTag ${tag:-unset}"
        if ! [[ "${tag}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            fail "${where} isn't an x.y.z release, bin/ci-orchestrator-image.sh says why"
            continue
        fi
        config="${work}/config-${n}.json"
        if ! helm template "${APP}" "${chart_dir}/${CHART#./}" -f "${values}" > "${work}/rendered.yaml" 2> "${work}/err"
        then
            fail "${where}: mac-k8s ${MAC_K8S_REF}'s chart doesn't render with its values: $(head -3 "${work}/err")"
            continue
        fi
        yq -r 'select(.kind == "ConfigMap") | .data["config.json"] // ""' "${work}/rendered.yaml" | sed '/^---$/d' \
            > "${config}"
        if [[ ! -s "${config}" ]]; then
            fail "${where}: mac-k8s ${MAC_K8S_REF}'s chart renders no ConfigMap with a config.json"
            continue
        fi
        if ! commit="$(release_commit "${tag}")"; then
            fail "${where}: no mac-k8s commit on ${MAC_K8S_REF} sets ${IMAGE_DIR}/VERSION to ${tag}"
            continue
        fi
        src="${work}/src-${tag}"
        if [[ ! -d "${src}" ]]; then
            mkdir -p "${src}"
            git -C "${mac_k8s}" archive "${commit}" "${IMAGE_DIR}/claude_orchestrator" | tar -x -C "${src}"
        fi
        if ! out="$(cd "${src}/${IMAGE_DIR}" && python3 -I -c '
import sys
sys.path.insert(0, ".")
from claude_orchestrator import config
config.load(sys.argv[1])
' "${config}" 2>&1)"; then
            fail "${where}: the ${tag} server, mac-k8s ${commit:0:7}, rejects the config mac-k8s ${MAC_K8S_REF}'s chart" \
                "renders, so its pod would exit and Helm roll back: $(tail -1 <<<"${out}"). Raise imageTag to a release" \
                "that reads it"
            continue
        fi
        echo "${where}: the ${tag} server, mac-k8s ${commit:0:7}, loads mac-k8s ${MAC_K8S_REF}'s rendered config"
        scheduler="${work}/scheduler-${n}.json"
        yq -r 'select(.kind == "ConfigMap") | .data["scheduler.json"] // ""' "${work}/rendered.yaml" | sed '/^---$/d' \
            > "${scheduler}"
        if [[ -s "${scheduler}" && -f "${src}/${IMAGE_DIR}/claude_orchestrator/scheduler.py" ]]; then
            yq -o=json '.scheduler // {}' "${values}" > "${work}/scheduler-values-${n}.json"
            if ! out="$(cd "${src}/${IMAGE_DIR}" && python3 -I -c '
import json, sys
sys.path.insert(0, ".")
from claude_orchestrator import scheduler
with open(sys.argv[1]) as f:
    rules = scheduler.parse_rules(json.load(f) or {})
with open(sys.argv[2]) as f:
    wanted = json.load(f) or {}
for key, value in wanted.items():
    if key in rules and rules[key] != value:
        raise ValueError(f"the release sets scheduler.{key} {value!r}, the server reads {rules[key]!r}")
print(", ".join(f"{k} {v}" for k, v in rules.items() if k in ("enabled", "maxRuns", "agentMemory", "reserveMemory")))
' "${scheduler}" "${work}/scheduler-values-${n}.json" 2>&1)"; then
                fail "${where}: the ${tag} server, mac-k8s ${commit:0:7}, doesn't read the scheduler.json mac-k8s" \
                    "${MAC_K8S_REF}'s chart renders as the release sets it, so it would keep its previous rules:" \
                    "$(tail -1 <<<"${out}")"
                continue
            fi
            echo "${where}: the ${tag} server reads the rendered scheduler rules: ${out}"
        fi
        checked=$((checked + 1))
    done
done

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} check(s) failed" >&2
    exit 1
fi
echo "Orchestrator config checked for ${checked} release(s)"
