#!/usr/bin/env bash

# Tests bin/ci-local-memory.sh offline, against a sample bin/ci-apps.sh rendering and a sample Kustomize app: it counts
# Deployments' replicas, DaemonSets once, VMSingles, the runner scale sets' listeners, the Kustomize app's workloads and
# LOCAL_CORE_MEMORY as the pods that always run, and a runner pod's native sidecars, e.g. BuildKit, in its request. It
# passes when they and one runner of each kind fit in LOCAL_DOCKER_MEMORY less the kind configuration's systemReserved
# and evictionHard memory, and fails when they don't, a runner pod doesn't limit its memory, or a CD runner pod
# requests more memory, or more CPU, than the smallest Claude agent runner pod.
# Needs python3, kubectl and yq.
# Usage: bin/ci-local-memory-test.sh
# Version: 1.2

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# runner_set <dir> <scale set> <maxRunners> <runner limit> [<sidecar request> [<sidecar CPU request>]]: an
# AutoscalingRunnerSet, a listener requesting 64Mi, a runner requesting 1Gi and 250m CPU, and a native sidecar, with
# 100m CPU unless its CPU request is given, when its request is given. The plain init container's requests don't count
function runner_set() {
    mkdir -p "${work}/rendered/$1"
    cat > "${work}/rendered/$1/upstream.yaml" <<YAML
apiVersion: actions.github.com/v1alpha1
kind: AutoscalingRunnerSet
metadata:
  name: $2
spec:
  runnerScaleSetName: $2
  maxRunners: $3
  listenerTemplate:
    spec:
      containers:
        - name: listener
          resources: {requests: {memory: 64Mi}, limits: {memory: 1Gi}}
  template:
    spec:
      initContainers:
        - name: init
          resources: {requests: {memory: 8Gi, cpu: "2"}}
$(if [[ -n "${5:-}" ]]; then printf '%s\n' '        - name: buildkit' '          restartPolicy: Always' \
    "          resources: {requests: {memory: $5, cpu: ${6:-100m}}, limits: {memory: 4Gi}}"; fi)
      containers:
        - name: runner
          resources: {requests: {memory: 1Gi, cpu: 250m}$(if [[ -n "$4" ]]; then echo ", limits: {memory: $4}"; fi)}
YAML
}
runner_set claude claude-example 3 4Gi 2Gi
runner_set cd cd-example 1 2Gi 2Gi
runner_set ci example-runners 3 4Gi

# An observability release: a Deployment of two 512Mi pods, one with a sidecar with no request, a DaemonSet, a VMSingle
mkdir -p "${work}/rendered/obs" "${work}/rendered/upstream" "${work}/rendered/sources"
cat > "${work}/rendered/obs/hr-0-upstream.yaml" <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: grafana
spec:
  replicas: 2
  template:
    spec:
      containers:
        - name: grafana
          resources: {requests: {memory: 512Mi}, limits: {memory: 1Gi}}
        - name: sidecar
---
apiVersion: apps/v1
kind: DaemonSet
metadata:
  name: node-collector
spec:
  template:
    spec:
      containers:
        - name: otc
          resources: {requests: {memory: 128M}, limits: {memory: 512Mi}}
---
apiVersion: operator.victoriametrics.com/v1beta1
kind: VMSingle
metadata:
  name: vm
spec:
  resources: {requests: {memory: 1Gi}, limits: {memory: 2Gi}}
YAML
# A HelmRelease and a Job aren't pods that always run
cat > "${work}/rendered/obs/chart.yaml" <<'YAML'
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: obs
---
apiVersion: batch/v1
kind: Job
metadata:
  name: loader
spec:
  template:
    spec:
      containers:
        - name: loader
          resources: {requests: {memory: 64Gi}}
YAML

# The Kustomize app, example/app main's deploy/kind, a 256Mi StatefulSet
source="${work}/sources/example/app/main/deploy/kind"
mkdir -p "${source}"
printf '%s\n' 'apiVersion: kustomize.config.k8s.io/v1beta1' 'kind: Kustomization' 'resources:' '  - db.yaml' \
    > "${source}/kustomization.yaml"
cat > "${source}/db.yaml" <<'YAML'
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: db
spec:
  template:
    spec:
      containers:
        - name: db
          resources: {requests: {memory: 256Mi}, limits: {memory: 1Gi}}
YAML
cat > "${work}/apps.yaml" <<'YAML'
apiVersion: fluxcd.controlplane.io/v1
kind: ResourceSetInputProvider
metadata:
  name: apps
  namespace: flux-system
spec:
  type: Static
  defaultValues:
    apps:
      - name: app
        namespace: app
        source:
          sourceGitHubOrg: example
          sourceGitHubRepo: app
          sourceBranch: main
          sourcePath: deploy/kind
      - name: obs
        namespace: obs
YAML
cat > "${work}/kind.yaml" <<'YAML'
kind: Cluster
kubeadmConfigPatches:
- |
  kind: KubeletConfiguration
  systemReserved:
    memory: 2Gi
  evictionHard:
    memory.available: 1Gi
YAML

export CI_LOCAL_MEMORY_RENDERED="${work}/rendered" SOURCE_REPOS_DIR="${work}/sources" LOCAL_CORE_MEMORY=1Gi

failures=0
# expect <pass|fail> <description> <Docker memory> <message the output must have>...
function expect() {
    local outcome="$1" description="$2" memory="$3"
    shift 3
    if LOCAL_DOCKER_MEMORY="${memory}" "${ROOT_DIR}/bin/ci-local-memory.sh" "${work}/apps.yaml" "${work}/kind.yaml" \
        > "${work}/out" 2>&1; then
        result=pass
    else
        result=fail
    fi
    local missing=""
    for message in "$@"; do
        grep -qF -- "${message}" "${work}/out" || missing="${message}"
    done
    if [[ "${result}" != "${outcome}" || -n "${missing}" ]]; then
        echo "FAIL: ${description}: expected ${outcome}${missing:+ with \"${missing}\"}, got ${result}:" >&2
        sed 's/^/    /' "${work}/out" >&2
        failures=$((failures + 1))
    else
        echo "ok: ${description}"
    fi
}

# Always run: 3 listeners 0.19Gi, grafana 2 x 0.5Gi, the DaemonSet once 0.12Gi, the VMSingle 1Gi, the Kustomize app's
# db 0.25Gi and LOCAL_CORE_MEMORY 1Gi, 3.56Gi. One of each runner: claude 1Gi and BuildKit 2Gi, cd 1Gi and BuildKit
# 2Gi, ci 1Gi, 7Gi
expect pass "they fit in 16Gi less 3Gi" 16Gi \
    "Node allocatable memory: 13.00Gi" "3.56Gi    " "request 10.56Gi of 13.00Gi" "memory checks passed" \
    "3.00Gi    6.00Gi   350m CPU  up to 1 x cd: AutoscalingRunnerSet cd-example runner" \
    "The smallest Claude agent runner pod requests 3.00Gi" \
    "The smallest Claude agent runner pod requests 350m CPU" \
    "1 x app: StatefulSet db" "2 x obs: Deployment grafana" "grafana containers sidecar request no memory"
expect fail "they don't fit in 13Gi less 3Gi" 13Gi "request 10.56Gi, more than the node's 10.00Gi"
# A CD runner pod bigger than the smallest agent runner pod waits behind agent pods, issue #328. A scale set with
# maxRunners 0 starts no pods, so it doesn't count
runner_set claude-off claude-off 0 4Gi
expect pass "a CD runner pod as big as the smallest agent runner pod" 16Gi "memory checks passed"
runner_set claude claude-example 3 4Gi 1536Mi
expect fail "a CD runner pod bigger than the smallest agent runner pod" 16Gi \
    "AutoscalingRunnerSet cd-example runner requests 3.00Gi, more than the smallest Claude agent runner pod, claude: AutoscalingRunnerSet claude-example runner, 2.50Gi"
rm -rf "${work}/rendered/claude-off"
runner_set claude claude-example 3 4Gi 2Gi
# Nor may it request more CPU, issue #487: a CPU request in cores, not millicores, is read too
runner_set cd cd-example 1 2Gi 2Gi 0.5
expect fail "a CD runner pod requesting more CPU than the smallest agent runner pod" 16Gi \
    "AutoscalingRunnerSet cd-example runner requests 750m CPU, more than the smallest Claude agent runner pod, claude: AutoscalingRunnerSet claude-example runner, 350m"
runner_set cd cd-example 1 2Gi 2Gi
runner_set ci example-runners 3 ""
expect fail "a runner pod with no memory limit" 16Gi "AutoscalingRunnerSet example-runners's runner pod's containers runner don't limit memory"

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} bin/ci-local-memory.sh test(s) failed" >&2
    exit 1
fi
echo "bin/ci-local-memory.sh tests passed"
