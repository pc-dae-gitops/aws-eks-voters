#!/usr/bin/env bash

# Checks the kind cluster's apps fit in a 24GB Mac's memory, see the Memory section of README.md. kind's node is a
# container in Docker Desktop's VM, which has LOCAL_DOCKER_MEMORY, default 16Gi, the setting README.md asks for. The
# node's allocatable memory is that less resources/kind.yaml's systemReserved memory and evictionHard
# memory.available, and the scheduler only starts a pod when its memory request fits in what's left of it.
# The pods that always run are the apps' Deployments, StatefulSets, DaemonSets and VMSingles, and every runner scale
# set's listener, from local-cluster/apps/inputs/apps.yaml, rendered with bin/ci-apps.sh, including the charts from
# mac-k8s, e.g. the claude-orchestrator and consul apps', and the Kustomize apps, those with a sourcePath, e.g. voters,
# rendered with kubectl kustomize, and LOCAL_CORE_MEMORY, default 2Gi, for what mac-k8s deploys and isn't in apps.yaml,
# e.g. Flux, Vault, cert-manager, External Secrets, the ingress controller and kube-state-metrics, whose requests the
# check doesn't render. It fails when:
#  - the pods that always run, and one runner of each kind, a CI, a Claude agent, claude-*, and a CD, cd-*, runner, the
#    biggest of each kind's requests, don't fit in the node's allocatable memory, so a job of each kind can always start
#  - a runner scale set's runner pod requests no memory, or doesn't limit it, so the scheduler can't keep it from
#    filling the node
#  - a CD runner pod, cd-*, requests more memory than the smallest Claude agent runner pod, claude-*. The CD pods'
#    priority class has preemptionPolicy: Never, and the scheduler starts a smaller, lower priority pod that fits
#    while a bigger one waits, so on a full node a bigger CD pod waited behind the agent pods, which took the memory
#    each finished agent run freed, issue #328. No bigger than an agent pod, it fits in what one frees, and goes first
#  - a CD runner pod requests more CPU than the smallest Claude agent runner pod, for the same reason: with 750m it
#    waited behind agent pods of 350m for the CPU each finished agent run freed, issue #487
# It prints each pod's memory requests and limits, the runners' at maxRunners, and warns about containers of the pods
# that always run with no memory request, e.g. the upstream charts' sidecars.
# Needs helm, yq, jq, python3, kubectl and git, see bin/ci-apps.sh. Kustomize apps' sources are cloned, or read from
# SOURCE_REPOS_DIR/<org>/<repository>/<branch> when it is set. CI_LOCAL_MEMORY_RENDERED, when set, is a bin/ci-apps.sh
# CI_APPS_WORK_DIR of the apps.yaml already rendered, and the check doesn't render it again.
# Usage: bin/ci-local-memory.sh [<apps.yaml> [<kind.yaml>]]
#   Default: local-cluster/apps/inputs/apps.yaml and resources/kind.yaml.
# Version: 1.3

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
apps="${1:-${ROOT_DIR}/local-cluster/apps/inputs/apps.yaml}"
kind_config="${2:-${ROOT_DIR}/resources/kind.yaml}"
docker_memory="${LOCAL_DOCKER_MEMORY:-16Gi}"
core_memory="${LOCAL_CORE_MEMORY:-2Gi}"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

rendered="${CI_LOCAL_MEMORY_RENDERED:-}"
if [[ -z "${rendered}" ]]; then
    rendered="${work}/rendered"
    echo "Rendering ${apps} with bin/ci-apps.sh"
    if ! CI_APPS_WORK_DIR="${rendered}" "${ROOT_DIR}/bin/ci-apps.sh" "${apps}" > "${work}/ci-apps.log" 2>&1; then
        cat "${work}/ci-apps.log" >&2
        echo "FAIL: bin/ci-apps.sh ${apps} failed" >&2
        exit 1
    fi
fi

# The node's systemReserved memory and evictionHard memory.available, from the kind configuration's KubeletConfiguration
# patches, the last one that sets them, as kubeadm applies them in order
reserved=0
eviction=100Mi  # The kubelet's default
if [[ -f "${kind_config}" ]]; then
    count="$(yq '.kubeadmConfigPatches | length' "${kind_config}")"
    for ((i = 0; i < count; i++)); do
        yq ".kubeadmConfigPatches[${i}]" "${kind_config}" > "${work}/patch.yaml"
        [[ "$(yq '.kind' "${work}/patch.yaml")" == "KubeletConfiguration" ]] || continue
        value="$(yq '.systemReserved.memory // ""' "${work}/patch.yaml")"
        [[ -z "${value}" ]] || reserved="${value}"
        value="$(yq '.evictionHard["memory.available"] // ""' "${work}/patch.yaml")"
        [[ -z "${value}" ]] || eviction="${value}"
    done
fi

# The Kustomize apps, rendered with kubectl kustomize
mkdir -p "${work}/kustomize"
yq -o=json '.spec.defaultValues.apps // []' "${apps}" |
    jq -r '.[] | select(.source.sourcePath != null) | [.name, .source.sourceGitServer // "github.com",
        .source.sourceGitHubOrg, .source.sourceGitHubRepo, .source.sourceBranch // "main", .source.sourcePath] | @tsv' |
    while IFS=$'\t' read -r app server org repo branch path; do
        source_dir="${SOURCE_REPOS_DIR:-${work}/sources}/${org}/${repo}/${branch}"
        if [[ ! -d "${source_dir}" ]]; then
            git clone --quiet --depth 1 --branch "${branch}" "https://${server}/${org}/${repo}.git" "${source_dir}"
        fi
        kubectl kustomize "${source_dir}/${path}" > "${work}/kustomize/${app}.yaml"
    done

python3 -I - "${rendered}" "${work}/kustomize" "${docker_memory}" "${reserved}" "${eviction}" "${core_memory}" <<'PYTHON'
import glob
import json
import os
import subprocess
import sys

rendered, kustomized, docker_memory, reserved, eviction, core_memory = sys.argv[1:]

UNITS = {"Ki": 2**10, "Mi": 2**20, "Gi": 2**30, "Ti": 2**40, "k": 10**3, "K": 10**3, "M": 10**6, "G": 10**9,
         "T": 10**12, "": 1}


def quantity(value):
    """Bytes in a Kubernetes memory quantity, e.g. 512Mi, 1G or 1073741824."""
    value = str(value)
    for unit in sorted(UNITS, key=len, reverse=True):
        if unit and value.endswith(unit):
            return float(value[:-len(unit)]) * UNITS[unit]
    return float(value)


def cpu(value):
    """Cores in a Kubernetes CPU quantity, e.g. 250m, 0.5 or 2."""
    value = str(value)
    return float(value[:-1]) / 1000 if value.endswith("m") else float(value)


def millicores(value):
    return f"{round(value * 1000)}m"


def pod_cpu(spec):
    """The pod's CPU request, its containers' and native sidecars', as the scheduler adds them."""
    containers = list(spec.get("containers") or [])
    containers += [c for c in spec.get("initContainers") or [] if c.get("restartPolicy") == "Always"]
    total = 0
    for container in containers:
        resources = container.get("resources") or {}
        r = (resources.get("requests") or {}).get("cpu")
        l = (resources.get("limits") or {}).get("cpu")
        # A container with a limit and no request requests its limit
        total += cpu(r if r is not None else l if l is not None else 0)
    return total


def gi(value):
    return f"{value / 2**30:.2f}Gi"


def documents(path):
    """The YAML file's documents, with yq, which is in every runner image, as JSON."""
    out = subprocess.run(["yq", "-o=json", "-I=0", "."], stdin=open(path), capture_output=True, text=True, check=True)
    docs = []
    decoder = json.JSONDecoder()
    text = out.stdout.strip()
    while text:
        doc, end = decoder.raw_decode(text)
        if doc:
            docs.append(doc)
        text = text[end:].strip()
    return docs


def pod_memory(spec):
    """The pod's memory request and limit, its containers' and native sidecars', and its containers with no request."""
    containers = list(spec.get("containers") or [])
    containers += [c for c in spec.get("initContainers") or [] if c.get("restartPolicy") == "Always"]
    request = limit = 0
    no_request, no_limit = [], []
    for container in containers:
        resources = container.get("resources") or {}
        r = (resources.get("requests") or {}).get("memory")
        l = (resources.get("limits") or {}).get("memory")
        if r is None:
            no_request.append(container["name"])
        if l is None:
            no_limit.append(container["name"])
        # A container with a limit and no request requests its limit
        request += quantity(r if r is not None else l if l is not None else 0)
        limit += quantity(l) if l is not None else 0
    return request, limit, no_request, no_limit


always_on = []  # (where, replicas, request, limit)
runners = []    # (where, kind, maxRunners, request, limit)
runner_cpu = {}  # where: CPU request
warnings = []
failures = []


def workload(where, doc):
    kind = doc.get("kind")
    name = f"{where}: {kind} {doc.get('metadata', {}).get('name')}"
    if kind in ("Deployment", "StatefulSet", "DaemonSet"):
        replicas = 1 if kind == "DaemonSet" else doc.get("spec", {}).get("replicas", 1)
        request, limit, no_request, _ = pod_memory(doc["spec"]["template"]["spec"])
        always_on.append((name, replicas, request, limit))
        if no_request:
            warnings.append(f"{name} containers {', '.join(no_request)} request no memory")
    elif kind == "VMSingle":
        resources = doc.get("spec", {}).get("resources") or {}
        request = quantity((resources.get("requests") or {}).get("memory", 0))
        limit = quantity((resources.get("limits") or {}).get("memory", 0))
        always_on.append((name, 1, request, limit))
        if not request:
            warnings.append(f"{name} requests no memory")
    elif kind == "AutoscalingRunnerSet":
        spec = doc["spec"]
        listener = (spec.get("listenerTemplate") or {}).get("spec")
        if listener:
            request, limit, no_request, _ = pod_memory(listener)
            always_on.append((f"{name} listener", 1, request, limit))
        request, limit, no_request, no_limit = pod_memory(spec["template"]["spec"])
        runner_set = spec.get("runnerScaleSetName", "")
        runner_kind = "claude" if runner_set.startswith("claude-") else "cd" if runner_set.startswith("cd-") else "ci"
        runners.append((f"{name} runner", runner_kind, spec.get("maxRunners", 0), request, limit))
        runner_cpu[f"{name} runner"] = pod_cpu(spec["template"]["spec"])
        if no_request:
            failures.append(f"{name}'s runner pod's containers {', '.join(no_request)} request no memory")
        if no_limit:
            failures.append(f"{name}'s runner pod's containers {', '.join(no_limit)} don't limit memory")


for release in sorted(glob.glob(os.path.join(rendered, "*", ""))):
    where = os.path.basename(os.path.dirname(release))
    if where in ("sources", "upstream"):
        continue
    for name in ("upstream.yaml", "chart.yaml", "hr-*-upstream.yaml"):
        for path in sorted(glob.glob(os.path.join(release, name))):
            for doc in documents(path):
                workload(where, doc)
for path in sorted(glob.glob(os.path.join(kustomized, "*.yaml"))):
    for doc in documents(path):
        workload(os.path.basename(path)[:-5], doc)
always_on.append(("mac-k8s's apps, LOCAL_CORE_MEMORY", 1, quantity(core_memory), 0))

allocatable = quantity(docker_memory) - quantity(reserved) - quantity(eviction)
print(f"Node allocatable memory: {gi(allocatable)}, Docker's {docker_memory} less systemReserved {reserved} and "
      f"evictionHard memory.available {eviction}")
print("\nPods that always run, request and limit, times replicas:")
total_request = total_limit = 0
for name, replicas, request, limit in always_on:
    total_request += replicas * request
    total_limit += replicas * limit
    print(f"  {gi(replicas * request):>9} {gi(replicas * limit):>9}  {replicas} x {name}")
print(f"  {gi(total_request):>9} {gi(total_limit):>9}  total")
print("\nRunners, each pod's request and limit, at most maxRunners at a time, the scheduler starts those that fit:")
for name, runner_kind, max_runners, request, limit in runners:
    print(f"  {gi(request):>9} {gi(limit):>9} {millicores(runner_cpu[name]):>6} CPU  up to {max_runners} x {name}")

one_of_each = {}
for name, runner_kind, max_runners, request, limit in runners:
    if max_runners and request > one_of_each.get(runner_kind, (0, ""))[0]:
        one_of_each[runner_kind] = (request, name)
needed = total_request + sum(request for request, _ in one_of_each.values())
print(f"\nThe pods that always run and one runner of each kind, {', '.join(sorted(one_of_each))}, request "
      f"{gi(needed)} of {gi(allocatable)}")
if needed > allocatable:
    failures.append(f"the pods that always run, {gi(total_request)}, and one runner of each kind, "
                    + ", ".join(f"{name} {gi(request)}" for request, name in one_of_each.values())
                    + f", request {gi(needed)}, more than the node's {gi(allocatable)}")

cd_pods = [(request, name) for name, runner_kind, max_runners, request, _ in runners
           if runner_kind == "cd" and max_runners]
claude_pods = [(request, name) for name, runner_kind, max_runners, request, _ in runners
               if runner_kind == "claude" and max_runners]
if cd_pods and claude_pods:
    smallest, smallest_name = min(claude_pods)
    print(f"The smallest Claude agent runner pod requests {gi(smallest)}, {smallest_name}")
    for request, name in cd_pods:
        if request > smallest:
            failures.append(f"{name} requests {gi(request)}, more than the smallest Claude agent runner pod, "
                            f"{smallest_name}, {gi(smallest)}, so it can wait behind agent pods on a full node, "
                            "issue #328")
    cd_cpu = [(runner_cpu[name], name) for _, name in cd_pods]
    claude_cpu = [(runner_cpu[name], name) for _, name in claude_pods]
    smallest, smallest_name = min(claude_cpu)
    print(f"The smallest Claude agent runner pod requests {millicores(smallest)} CPU, {smallest_name}")
    for request, name in cd_cpu:
        if request > smallest:
            failures.append(f"{name} requests {millicores(request)} CPU, more than the smallest Claude agent runner "
                            f"pod, {smallest_name}, {millicores(smallest)}, so it can wait behind agent pods on a full "
                            "node, issue #487")

for warning in warnings:
    print(f"WARNING: {warning}")
for failure in failures:
    print(f"FAIL: {failure}", file=sys.stderr)
if failures:
    print(f"{len(failures)} memory check(s) failed", file=sys.stderr)
    sys.exit(1)
print("memory checks passed")
PYTHON
