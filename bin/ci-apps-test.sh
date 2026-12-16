#!/usr/bin/env bash

# Tests bin/ci-apps.sh's policy and variable checks, and bin/ci-yaml.sh, on sample files: the repository's apps pass,
# and a non-CD app with BuildKit or the Docker Hub credentials, a runner set without runnerImage or with an image in the
# kind cluster's local registry, a voters app without votersRegistry or with the local registry, a cluster-config
# registry that isn't a host, a variable with no value, a mac-k8s chart that's missing or renders an invalid resource
# and a broken YAML file fail, and a valid mac-k8s chart passes.
# Usage: bin/ci-apps-test.sh
# Version: 1.3

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

failures=0
# expect <pass|fail> <description> <command>...
function expect() {
    local want="$1" description="$2" got=pass
    shift 2
    "$@" > "${work}/output" 2>&1 || got=fail
    if [[ "${got}" != "${want}" ]]; then
        echo "FAIL: ${description}: expected ${want}, got ${got}" >&2
        sed 's/^/    /' "${work}/output" >&2
        failures=$((failures + 1))
    fi
}

# cluster <name> [<registry>] < apps YAML: a cluster folder with the apps and a cluster-config, prints its apps.yaml path
function cluster() {
    mkdir -p "${work}/$1/apps/inputs" "${work}/$1/flux"
    cat > "${work}/$1/flux/cluster-config.yaml" <<CONFIG
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: cluster-config
  namespace: flux-system
data:
  storageClass: standard
  clusterType: k8s
  registry: "${2:-}"
CONFIG
    cat > "${work}/$1/apps/inputs/apps.yaml"
    echo "${work}/$1/apps/inputs/apps.yaml"
}

# app <name> <values YAML, indented for a release's values> [<secrets YAML, indented for an app's secrets>]
function app() {
    cat <<APP
apiVersion: fluxcd.controlplane.io/v1
kind: ResourceSetInputProvider
metadata:
  name: apps
  namespace: flux-system
spec:
  type: Static
  defaultValues:
    apps:
      - name: $1
        namespace: $1
        secrets:
          gitops-read:
            username: git
${3:-}
        releases:
          - name: runners
            chart: ./local-cluster/apps/arc-runners/chart
            values:
              githubConfigUrl: https://github.com/example/repository
              githubConfigSecret: example-gha
              runnerScaleSetName: $1
              region: local
${RUNNER_IMAGE-              runnerImage: paulcarltondae/arc-runner:0.5.0}
$2
APP
}

BUILDKIT='              runner:
                buildkit:
                  enabled: true'
ENV_FROM='              runner:
                envFromSecrets:
                  - dockerhub-credentials'
SECRET='          dockerhub-credentials:
            DOCKERHUB_USERNAME: example'

expect pass "the repository's apps" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only
expect pass "a cd-* app with BuildKit and the Docker Hub credentials" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app cd-example "${BUILDKIT}
                envFromSecrets:
                  - dockerhub-credentials" "${SECRET}" | cluster cd)"
expect fail "a non-CD app with BuildKit" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${BUILDKIT}" | cluster buildkit)"
expect fail "a non-CD app with the Docker Hub credentials in its environment" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app example "${ENV_FROM}" | cluster env)"
expect fail "a non-CD app with the dockerhub-credentials secret" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app example "" "${SECRET}" | cluster secret)"
expect fail "a runner set without runnerImage" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(RUNNER_IMAGE='' app example "" | cluster no-image)"
expect fail "a runner set with an image in the kind cluster's local registry" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(RUNNER_IMAGE='              runnerImage: localhost:5001/arc-runner:0.5.0' app example "" |
        cluster local-image)"

# voters_app [<config YAML, indented for an app's config>]: a pc-dae-voters/voters app
function voters_app() {
    cat <<APP
apiVersion: fluxcd.controlplane.io/v1
kind: ResourceSetInputProvider
metadata:
  name: apps
  namespace: flux-system
spec:
  type: Static
  defaultValues:
    apps:
      - name: voters
        namespace: voters
        source:
          sourceGitServer: github.com
          sourceGitHubOrg: pc-dae-voters
          sourceGitHubRepo: voters
          sourceBranch: main
          sourcePath: deploy/kind
        config:
          votersImageTag: "0.3.0"
${1:-}
APP
}
expect pass "a voters app with votersRegistry" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(voters_app '          votersRegistry: docker.io/paulcarltondae' | cluster voters-registry)"
expect fail "a voters app without votersRegistry" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(voters_app | cluster voters-no-registry)"
for registry in localhost localhost:5001 localhost:5001/voters; do
    expect fail "a voters app with votersRegistry ${registry}" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
        "$(voters_app "          votersRegistry: ${registry}" | cluster "voters-${registry//[\/:]/-}")"
done

for registry in "" localhost localhost:5001 registry.example.com registry.example.com:5000/mirror; do
    expect pass "cluster-config registry \"${registry}\"" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
        "$(app example "" | cluster "registry-${registry//[\/:.]/-}" "${registry}")"
done
expect fail "cluster-config registry that's a Docker Hub account" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app example "" | cluster account paulcarltondae)"
expect fail "an apps file that isn't a ResourceSetInputProvider" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(echo 'kind: ConfigMap' | cluster other)"
# Rendering stops at the substitution, before it clones mac-k8s
# shellcheck disable=SC2016 # the variable is for bin/ci-apps.sh to substitute
expect fail "a variable with no value" "${ROOT_DIR}/bin/ci-apps.sh" \
    "$(app example '              storageClass: ${noSuchVariable}' | cluster variable)"

# A release of a chart in another repository whose values have a URL of a service in a namespace with no app. The
# check is before the clone, so it needs no network
cat <<'APPS' | cluster service > /dev/null
apiVersion: fluxcd.controlplane.io/v1
kind: ResourceSetInputProvider
metadata:
  name: apps
  namespace: flux-system
spec:
  type: Static
  defaultValues:
    apps:
      - name: grafana
        namespace: grafana
        source:
          sourceGitServer: github.com
          sourceGitHubOrg: example
          sourceGitHubRepo: no-such-repository
        releases:
          - name: grafana
            chart: ./grafana
            values:
              datasources:
                loki:
                  url: http://loki.no-such-namespace.svc:3100
APPS
expect fail "a service URL in a namespace with no app" "${ROOT_DIR}/bin/ci-apps.sh" \
    "${work}/service/apps/inputs/apps.yaml"
if ! grep -q "loki.no-such-namespace.svc:3100 is in namespace no-such-namespace, which has no app" "${work}/output"; then
    echo "FAIL: a service URL in a namespace with no app: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi

# A release of a chart in mac-k8s other than the arc-runners chart, e.g. the claude-monitor app's, rendered against a
# stand-in mac-k8s, MAC_K8S_DIR, with a chart whose ConfigMap has the substituted values, or an invalid one
mkdir -p "${work}/mac-k8s/charts/good/templates" "${work}/mac-k8s/charts/invalid/templates"
for chart in good invalid; do
    printf 'apiVersion: v2\nname: %s\nversion: 0.1.0\n' "${chart}" > "${work}/mac-k8s/charts/${chart}/Chart.yaml"
done
cat > "${work}/mac-k8s/charts/good/templates/configmap.yaml" <<'CHART'
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ .Release.Name }}
data:
  clusterName: {{ .Values.clusterName | quote }}
  clusterType: {{ .Values.clusterType | quote }}
CHART
cat > "${work}/mac-k8s/charts/invalid/templates/configmap.yaml" <<'CHART'
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ .Release.Name }}
data:
  clusterName: {{ .Values.clusterName | quote }}
spec:
  notAField: true
CHART
# mac_k8s_app <chart>: an app with a release of the mac-k8s chart
function mac_k8s_app() {
    cat <<APP
apiVersion: fluxcd.controlplane.io/v1
kind: ResourceSetInputProvider
metadata:
  name: apps
  namespace: flux-system
spec:
  type: Static
  defaultValues:
    apps:
      - name: monitor
        namespace: monitor
        source:
          sourceSecret: gitops-read
        releases:
          - name: monitor
            chart: ./charts/$1
            values:
              clusterName: \${clusterName:=example}
APP
}
expect pass "a release of a chart in mac-k8s" env MAC_K8S_DIR="${work}/mac-k8s" "${ROOT_DIR}/bin/ci-apps.sh" \
    "$(mac_k8s_app good | cluster mac-k8s-good)"
expect fail "a release of a chart that isn't in mac-k8s" env MAC_K8S_DIR="${work}/mac-k8s" "${ROOT_DIR}/bin/ci-apps.sh" \
    "$(mac_k8s_app no-such-chart | cluster mac-k8s-missing)"
expect fail "a release of a mac-k8s chart with an invalid resource" env MAC_K8S_DIR="${work}/mac-k8s" \
    "${ROOT_DIR}/bin/ci-apps.sh" "$(mac_k8s_app invalid | cluster mac-k8s-invalid)"

printf 'key: value\n' > "${work}/good.yaml"
printf 'key: [value\n' > "${work}/broken.yaml"
printf 'key: value\nkey: other\n' > "${work}/duplicate.yaml"
expect pass "a valid YAML file" "${ROOT_DIR}/bin/ci-yaml.sh" "${work}/good.yaml"
expect fail "a broken YAML file" "${ROOT_DIR}/bin/ci-yaml.sh" "${work}/broken.yaml"
expect fail "a YAML file with a duplicate key" "${ROOT_DIR}/bin/ci-yaml.sh" "${work}/duplicate.yaml"

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} test(s) failed" >&2
    exit 1
fi
echo "bin/ci-apps.sh and bin/ci-yaml.sh tests passed"
