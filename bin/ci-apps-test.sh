#!/usr/bin/env bash

# Tests bin/ci-apps.sh's policy and variable checks, and bin/ci-yaml.sh, on sample files: the repository's apps pass,
# and a general app with BuildKit, a non-CD app, a Claude agent one too, with the Docker Hub credentials, a Claude agent
# runner set without BuildKit, a cd-* app without runner.priorityClass.create, a Claude agent app with
# runner.priorityClass, a CI app with a runner.priorityClass.value not below the cd-* apps', the chart's 1000 by
# default, any app with runner.priorityClass.name or preemptionPolicy PreemptLowerPriority,
# a runner set without runnerImage or with an image in the kind cluster's local registry, a
# Claude agent runner set without runner.resources' requests and limits, a voters app
# without votersRegistry or with the local registry, a cd-* app or an app on a cluster that isn't kind with
# runner.cache.enabled, a non-Claude app or an app on a cluster that isn't kind with targetReader, a runner set on a
# cluster that isn't kind without listener requests or with a listener CPU request over 100m, a BuildKit runner set on a
# cluster that isn't kind without a BuildKit CPU limit or with one over 2 CPUs, a runner set on any cluster that
# prints the runner's diagnostic log to stdout, without runner.env.printLogToStdout "0", a Claude agent
# runner set without the Grafana Viewer token, read from Vault where the cluster's grafana app pushes it, a Viewer
# token in a { pushed: true } secret, with a mac-k8s that doesn't know that marker, CLAUDE_AGENT_GRAFANA_URL, the CA for Grafana's ingress, on a kind cluster
# with the target cluster's Grafana, or with its own Grafana's ingress without runner.hostAliases for it,
# or on a cluster that isn't kind AWS_REGION or its namespace in the EKS config's claude_agent_namespaces, an EKS config
# naming a namespace without a claude-* app, a claude-orchestrator app without runnerPrefix, with one other than local on a kind cluster, or other than its Claude agent runner sets' prefix on a cluster that isn't kind,
# or with a mac-k8s chart that doesn't declare it, on a kind cluster without a variable config.contextBundle.cluster,
# with config.dailyReview on a cluster that isn't kind, not a boolean, without a repo or one not in its repositories,
# with a New Relic key that isn't an environment variable, a newRelicApiKeySecret that isn't its secret, or a New Relic
# account without a key, an ID, a US or EU region or a cluster, with config.actions.enabled or dryRun not a boolean, with actions on
# and admissionPolicy off, deniedNamespaces without flux-system, or a mac-k8s chart without config.actions, two of them, one with a GitHub App ID that isn't an environment variable or a repository in a namespace that isn't a Claude
# agent runner set's, a selfPaths entry that isn't a non-empty relative path, or on a kind cluster a mac-k8s entry
# without images/claude-orchestrator/ in its selfPaths, a Claude agent runner set without sessionStore, with another sessionStore.url or a namespace the
# orchestrator doesn't let in, on a cluster with the orchestrator, or with sessionStore on one without it, a distributed
# Loki on a
# cluster that isn't kind without every component's CPU and memory requests, with the pattern ingester's under 250m
# CPU or 2Gi, or, unless it disables the pattern ingester, without pattern ingester timeouts above Loki's defaults, a
# kind cluster's monolithic Loki that doesn't disable the pattern ingester, a
# Loki on any cluster, kind or not, monolithic or distributed, without ingestion limits above Loki's defaults, an otel
# gateway release that tunes its memory with GOMEMLIMIT above the memory_limiter's soft limit, a spike limit not below
# its limit or a percentage that isn't a number, or that turns on pprof on an endpoint off the loopback interface, a
# kind cluster's mimir release that isn't monolithic, a victoria-metrics app or chart release on a kind cluster, a
# monolithic mimir release whose chart renders the distributed Mimir, a HelmRelease of mimir-distributed, and no
# StatefulSet mimir, as an observability main older than its mimir chart 0.2.0 does, a monolithic mimir release with
# GOMEMLIMIT, monolithic.goMemLimitPercentage, the chart's 85% by default, less than 5 points below
# KubeContainerMemoryHigh's 70% or not a number, or less than 512MiB below it, of its memory limit, the chart's 2Gi by
# default, or a memory limit that isn't a quantity, or whose chart renders another GOMEMLIMIT, a kind cluster's monolithic
# mimir release without monolithic.storage.storageClass local-node or
# persistentVolumeClaimRetentionPolicy.whenDeleted Delete, or whose chart renders another storage class or no retention
# policy, a kind cluster's grafana release
# without grafana.persistence.enabled true, a tempo release with GOMEMLIMIT, goMemLimitPercentage, the chart's 85% by
# default, less than 5 points below KubeContainerMemoryHigh's 70% or not a number, a voters app whose votersTracing
# isn't the string "true" or "false", or, with "true", whose votersOtelEndpoint isn't an otel gateway app's namespace,
# with no tempo app, an otel gateway release without targets.tempo.enabled, a grafana release without
# datasources.tempo.enabled, or their endpoint and URL not in a tempo app's namespace, a cluster-config
# registry that isn't a host, a variable with no
# value and a broken YAML file fail. An app's deploy.preScript and deploy.postScript, pc-dae-gitops/mac-k8s#207, pass as
# a tracked, executable bin/apps/*.sh that passes shellcheck, and fail when anything else, see the cases below.
# And bin/ci-apps-restored.sh: the repository's commented out apps, and a sample
# that restores with empty App IDs in its cluster-config, pass, and samples that aren't valid YAML once restored, or
# break a policy, fail. And bin/ci-runner-scale-sets.sh: the repository's scale set names pass, and a name in two
# clusters' apps, or a runner set without one, fail.
# Usage: bin/ci-apps-test.sh
# Version: 1.28

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
# The copies of the repository's apps.yaml files outside it check their deploy scripts here, see bin/ci-apps.sh
export CI_APPS_REPO="${ROOT_DIR}"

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

# cluster <name> [<registry>] [<kindCluster>] < apps YAML: a cluster folder with the apps and a cluster-config, kind's by
# default, prints its apps.yaml path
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
  kindCluster: "${3:-true}"
CONFIG
    cat > "${work}/$1/apps/inputs/apps.yaml"
    echo "${work}/$1/apps/inputs/apps.yaml"
}

# app <name> <values YAML, indented for a release's values> [<secrets YAML, indented for an app's secrets>]
function app_raw() {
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

# The grafana app a cluster with Claude agent runner sets has: it makes the agent's Grafana Viewer token and pushes it
# to Vault, at apps/grafana/claude-grafana-viewer-token, which the runner sets read with { external: true }, #330
PUSHED_GRAFANA_APP='name: grafana
namespace: grafana
source:
  sourceGitServer: github.com
  sourceGitHubOrg: example
  sourceGitHubRepo: observability
secrets:
  claude-grafana-viewer-token: { pushed: true }
releases:
  - name: grafana
    chart: ./grafana/grafana
    values:
      serviceAccountTokens:
        enabled: true
        accounts:
          - name: claude-agent
            role: Viewer
            secretName: claude-grafana-viewer-token
            secretKey: GRAFANA_SERVICE_ACCOUNT_TOKEN
            remoteKey: apps/grafana/claude-grafana-viewer-token
      alerting:
        github:
          enabled: true
        rules:
          enabled: true
      grafana:
        persistence:
          enabled: true'

# app <app arguments>: app_raw's runner set with runner.env.printLogToStdout "0", which every cluster's runner sets
# need, unless its values already set it, and for a claude-* app the grafana app, PUSHED_GRAFANA, PUSHED_GRAFANA_APP
# by default, none when it is empty
function app() {
    app_raw "$@" | yq 'with(.spec.defaultValues.apps[].releases[] | select(.chart == "./local-cluster/apps/arc-runners/chart") |
        .values | select((.runner.env // {}) | has("printLogToStdout") | not); .runner.env.printLogToStdout = "0")' |
        if [[ "$1" == claude-* && -n "${PUSHED_GRAFANA-${PUSHED_GRAFANA_APP}}" ]]; then
            GRAFANA="${PUSHED_GRAFANA-${PUSHED_GRAFANA_APP}}" yq '.spec.defaultValues.apps += [env(GRAFANA)]'
        else
            cat
        fi
}

BUILDKIT='              runner:
                buildkit:
                  enabled: true'
ENV_FROM='              runner:
                envFromSecrets:
                  - dockerhub-credentials'
# The cd-* apps' runner sets schedule their pods first, appended to a runner: block
PRIORITY='                priorityClass:
                  create: true'
SECRET='          dockerhub-credentials:
            DOCKERHUB_USERNAME: example'

expect pass "the repository's apps" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only
expect pass "a cd-* app with BuildKit and the Docker Hub credentials" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app cd-example "${BUILDKIT}
${PRIORITY}
                envFromSecrets:
                  - dockerhub-credentials" "${SECRET}" | cluster cd)"
expect fail "a cd-* app without runner.priorityClass.create" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app cd-example "${BUILDKIT}" | cluster cd-no-priority)"
expect fail "a cd-* app with runner.priorityClass.create false" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app cd-example "${BUILDKIT}
${PRIORITY/true/false}" | cluster cd-priority-off)"
expect pass "a general app with runner.priorityClass.create and a value below CD's" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app example "${BUILDKIT/buildkit:/cache:}
${PRIORITY}
                  value: 500" | cluster priority-ci)"
expect fail "a general app with runner.priorityClass.create at the default value, CD's" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app example "${BUILDKIT/buildkit:/cache:}
${PRIORITY}" | cluster priority)"
expect fail "a general app with runner.priorityClass.value 1000" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app example "${BUILDKIT/buildkit:/cache:}
${PRIORITY}
                  value: 1000" | cluster priority-1000)"
expect fail "a cd-* app with preemptionPolicy PreemptLowerPriority" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app cd-example "${BUILDKIT}
${PRIORITY}
                  preemptionPolicy: PreemptLowerPriority" | cluster cd-preempt)"
expect fail "an arc-* app with runner.priorityClass.name" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app arc-example "${BUILDKIT/buildkit:/cache:}
                priorityClass:
                  name: example" | cluster arc-priority)"
expect fail "a general app with BuildKit" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app example "${BUILDKIT}" | cluster buildkit)"
expect fail "an arc-* app with BuildKit" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app arc-example "${BUILDKIT}" | cluster arc-buildkit)"
expect fail "a Claude agent app with the dockerhub-credentials secret" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${BUILDKIT}
                resources:
                  requests:
                    cpu: 500m
                    memory: 1Gi
                  limits:
                    cpu: \"4\"
                    memory: 8Gi" "${SECRET}" | cluster claude-secret)"
expect fail "a non-CD app with the Docker Hub credentials in its environment" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app example "${ENV_FROM}" | cluster env)"
expect fail "a non-CD app with the dockerhub-credentials secret" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app example "" "${SECRET}" | cluster secret)"
expect fail "a runner set without runnerImage" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(RUNNER_IMAGE='' app example "" | cluster no-image)"
expect fail "a runner set with an image in the kind cluster's local registry" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(RUNNER_IMAGE='              runnerImage: localhost:5001/arc-runner:0.5.0' app example "" |
        cluster local-image)"

# A Claude agent runner set builds images with BuildKit, and sets runner.resources
RESOURCES='              runner:
                buildkit:
                  enabled: true
                resources:
                  requests:
                    cpu: 500m
                    memory: 1Gi
                  limits:
                    cpu: "4"
                    memory: 8Gi'
# A kind cluster's Claude agent runner set: Grafana's Viewer token and ingress, the local CA, and the target reader
GRAFANA_SECRET='          apps/grafana/claude-grafana-viewer-token: { external: true }'
CLAUDE_ENV_FROM='                envFromSecrets:
                  - claude-grafana-viewer-token'
GRAFANA_URL='                  - name: CLAUDE_AGENT_GRAFANA_URL
                    value: https://grafana.example.com'
GRAFANA_CA_FILE='                  - name: CLAUDE_AGENT_GRAFANA_CA_FILE
                    value: /etc/ssl/certs/custom-ca.crt'
CUSTOM_CA='              customCA:
                enabled: true
                configMapName: local-ca
                key: CA.cer
                completeBundle: false'
KIND_TARGET_READER='              targetReader:
                enabled: true'
KIND_CLAUDE="${RESOURCES}
${CLAUDE_ENV_FROM}
                extraEnv:
${GRAFANA_URL}
${GRAFANA_CA_FILE}
${CUSTOM_CA}
${KIND_TARGET_READER}"
expect pass "a Claude agent runner set with runner.resources" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${KIND_CLAUDE}" "${GRAFANA_SECRET}" | cluster claude-resources)"
expect fail "a Claude agent runner set with runner.priorityClass" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${RESOURCES}
${PRIORITY}
${CLAUDE_ENV_FROM}
                extraEnv:
${GRAFANA_URL}
${GRAFANA_CA_FILE}
${CUSTOM_CA}
${KIND_TARGET_READER}" "${GRAFANA_SECRET}" | cluster claude-priority)"
expect fail "a Claude agent runner set without runner.resources" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "" | cluster claude-no-resources)"
expect fail "a Claude agent runner set without BuildKit" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "$(sed '/buildkit:/,/enabled: true/d' <<<"${RESOURCES}")" | cluster claude-no-buildkit)"
expect fail "a Claude agent runner set with BuildKit off" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${RESOURCES/enabled: true/enabled: false}" | cluster claude-buildkit-off)"
expect fail "a Claude agent runner set without a CPU limit" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "$(grep -v 'cpu: "4"' <<<"${RESOURCES}")" | cluster claude-no-cpu-limit)"
expect pass "a non-Claude runner set without runner.resources" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app example "" | cluster no-resources)"

CACHE='              runner:
                cache:
                  enabled: true'
expect pass "a kind cluster's runner set with runner.cache.enabled" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app example "${CACHE}" | cluster cache)"
expect fail "a cd-* app with runner.cache.enabled" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app cd-example "${CACHE}
${PRIORITY}" | cluster cd-cache)"
# A cluster that isn't kind's runner sets must set small listener requests, and not print the runner's diagnostic log
# to stdout
LISTENER='              listener:
                resources:
                  requests:
                    cpu: 25m
                    memory: 64Mi'
NO_STDOUT_LOG='                env:
                  printLogToStdout: "0"'
EKS_RUNNER="${LISTENER}
              runner:
${NO_STDOUT_LOG}"
expect fail "a runner set with runner.cache.enabled on a cluster that isn't kind" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app example "${LISTENER}
${CACHE}" | cluster eks-cache "" false)"
expect pass "a runner set without the cache on a cluster that isn't kind" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app example "${EKS_RUNNER}" | cluster eks-no-cache "" false)"

# Every cluster's runner sets, kind's too, #295, must not print the runner's diagnostic log to stdout
expect fail "a kind cluster's runner set without runner.env.printLogToStdout" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app_raw example "" | cluster kind-stdout-log)"
expect fail "a runner set without runner.env.printLogToStdout on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(app_raw example "${LISTENER}" | cluster eks-stdout-log "" false)"
for value in '"0"' 0 false '"false"'; do
    expect pass "a kind cluster's runner set with runner.env.printLogToStdout ${value}" \
        "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
        "$(app_raw example "              runner:
${NO_STDOUT_LOG/\"0\"/${value}}" | cluster "kind-stdout-log-${value//\"/q}")"
    expect pass "a runner set with runner.env.printLogToStdout ${value} on a cluster that isn't kind" \
        "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
        "$(app_raw example "${EKS_RUNNER/\"0\"/${value}}" | cluster "eks-stdout-log-${value//\"/q}" "" false)"
done
for value in '"1"' 1 true '""'; do
    expect fail "a kind cluster's runner set with runner.env.printLogToStdout ${value}" \
        "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
        "$(app_raw example "              runner:
${NO_STDOUT_LOG/\"0\"/${value}}" | cluster "kind-stdout-log-${value//\"/q}")"
    expect fail "a runner set with runner.env.printLogToStdout ${value} on a cluster that isn't kind" \
        "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
        "$(app_raw example "${EKS_RUNNER/\"0\"/${value}}" | cluster "eks-stdout-log-${value//\"/q}" "" false)"
done

expect pass "a kind cluster's runner set without listener requests" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app example "" | cluster kind-no-listener)"
expect fail "a runner set without listener requests on a cluster that isn't kind" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app example "" | cluster eks-no-listener "" false)"
expect fail "a runner set without a listener memory request on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app example "$(grep -v 'memory: 64Mi' <<<"${LISTENER}")" | cluster eks-no-listener-memory "" false)"
for cpu in 0.1 100m 1m; do
    expect pass "a runner set with a ${cpu} listener CPU request on a cluster that isn't kind" \
        "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
        "$(app example "${EKS_RUNNER/cpu: 25m/cpu: ${cpu}}" | cluster "eks-listener-${cpu//./-}" "" false)"
done
for cpu in 500m 101m 0.5 1 '"1"' 1Ki; do
    expect fail "a runner set with a ${cpu} listener CPU request on a cluster that isn't kind" \
        "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
        "$(app example "${LISTENER/cpu: 25m/cpu: ${cpu}}" | cluster "eks-listener-${cpu//[.\"]/-}" "" false)"
done

# A cluster that isn't kind's BuildKit runner sets must limit BuildKit's CPU
BUILDKIT_LIMIT="${LISTENER}
${BUILDKIT}
                  resources:
                    limits:
                      cpu: \"2\"
${NO_STDOUT_LOG}
${PRIORITY}"
expect pass "a kind cluster's cd-* app with BuildKit and no BuildKit CPU limit" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app cd-example "${BUILDKIT}
${PRIORITY}" | cluster kind-buildkit-no-limit)"
expect fail "a cd-* app with BuildKit and no BuildKit CPU limit on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app cd-example "${LISTENER}
${BUILDKIT}
${PRIORITY}" | cluster eks-buildkit-no-limit "" false)"
for cpu in '"2"' 2 1500m 0.5; do
    expect pass "a cd-* app with a ${cpu} BuildKit CPU limit on a cluster that isn't kind" \
        "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
        "$(app cd-example "${BUILDKIT_LIMIT/cpu: \"2\"/cpu: ${cpu}}" | cluster "eks-buildkit-${cpu//[.\"]/-}" "" false)"
done
for cpu in '"4"' 2001m 2.5 1Ki; do
    expect fail "a cd-* app with a ${cpu} BuildKit CPU limit on a cluster that isn't kind" \
        "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
        "$(app cd-example "${BUILDKIT_LIMIT/cpu: \"2\"/cpu: ${cpu}}" | cluster "eks-buildkit-${cpu//[.\"]/-}" "" false)"
done

TARGET_READER="${RESOURCES}
              targetReader:
                enabled: true"
expect pass "a kind cluster's Claude agent runner set with targetReader" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${KIND_CLAUDE}" "${GRAFANA_SECRET}" | cluster target-reader)"
expect fail "a non-Claude runner set with targetReader" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app cd-example "${RESOURCES}
${PRIORITY}
              targetReader:
                enabled: true" | cluster cd-target-reader)"
expect fail "a Claude agent runner set with targetReader on a cluster that isn't kind" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app claude-example "${LISTENER}
${TARGET_READER}" | cluster eks-target-reader "" false)"

# Every Claude agent runner set has Grafana and the target's read-only access
expect fail "a Claude agent runner set without the claude-grafana-viewer-token secret" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app claude-example "${KIND_CLAUDE}" | cluster claude-no-grafana-secret)"
# shellcheck disable=SC2016 # Flux's variable, substituted by deploy-apps.sh, not the shell
expect fail "a Claude agent runner set whose Grafana token is from an environment variable, not the grafana app's" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${KIND_CLAUDE}" '          claude-grafana-viewer-token:
            GRAFANA_SERVICE_ACCOUNT_TOKEN: ${CLAUDE_GRAFANA_VIEWER_TOKEN}' | cluster claude-env-grafana-token)"
expect fail "a Claude agent runner set whose Grafana token isn't { external: true }" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app claude-example "${KIND_CLAUDE}" "${GRAFANA_SECRET/external/pushed}" |
        cluster claude-not-external-grafana-token)"
# The Claude agent runner sets' New Relic access, #405: newrelic [<key>] [<region>] < apps YAML adds the
# claude-newrelic-api-key secret, its runner.envFromSecrets entry and CLAUDE_AGENT_NEWRELIC_REGION to each app whose
# name matches the regular expression NR_APPS, every claude-* app when it is unset
function newrelic() {
    KEY="${1:-\${CLAUDE_NEWRELIC_API_KEY\}}" REGION="${2:-EU}" PATTERN="${NR_APPS:-^claude-}" yq '
        (.spec.defaultValues.apps[] | select(.name | test(strenv(PATTERN)))) |= (
            .secrets."claude-newrelic-api-key" = {"NEW_RELIC_API_KEY": strenv(KEY),
                "CLAUDE_AGENT_NEWRELIC_ACCOUNT_ID": "${NEWRELIC_ACCOUNT_ID}"} |
            (.releases[] | select(.chart == "./local-cluster/apps/arc-runners/chart") | .values.runner) |= (
                .envFromSecrets += ["claude-newrelic-api-key"] |
                .extraEnv += [{"name": "CLAUDE_AGENT_NEWRELIC_REGION", "value": strenv(REGION)}]))'
}
# With no grafana app, as since New Relic replaced it, #405, an agent's Grafana settings point at nothing
expect fail "a Claude agent runner set with Grafana settings in a cluster without a grafana app" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(PUSHED_GRAFANA='' app claude-example "${KIND_CLAUDE}" \
        "${GRAFANA_SECRET}" | newrelic | cluster claude-no-grafana-app)"
if ! grep -q "has Grafana settings, claude-grafana-viewer-token or CLAUDE_AGENT_GRAFANA_\*, but the cluster has no" \
    "${work}/output"; then
    echo "FAIL: a Claude agent runner set with Grafana settings without a grafana app: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
# KIND_CLAUDE without its Grafana settings, as the clusters' agents have had since #405
NO_GRAFANA_CLAUDE="$(PUSHED_GRAFANA='' app claude-example "${KIND_CLAUDE}" |
    yq '(.spec.defaultValues.apps[0].releases[0].values.runner) |= (
        .envFromSecrets = [.envFromSecrets[] | select(. != "claude-grafana-viewer-token")] |
        .extraEnv = [.extraEnv[] | select(.name | test("^CLAUDE_AGENT_GRAFANA_") | not)] | del(.hostAliases))')"
expect pass "a Claude agent runner set with New Relic and no Grafana, in a cluster without a grafana app" \
    "${ROOT_DIR}/bin/ci-apps.sh" "$(newrelic <<<"${NO_GRAFANA_CLAUDE}" | cluster claude-newrelic-only)"
expect fail "a Claude agent runner set with neither Grafana nor New Relic, in a cluster without a grafana app" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(cluster claude-no-observability <<<"${NO_GRAFANA_CLAUDE}")"
if ! grep -q "with no grafana app, every one needs, the agent has no New Relic access" "${work}/output"; then
    echo "FAIL: a Claude agent runner set with neither Grafana nor New Relic: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "a Claude agent runner set whose grafana app pushes its token to another path" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(PUSHED_GRAFANA="${PUSHED_GRAFANA_APP/remoteKey: apps\/grafana\//remoteKey: apps/grafana/other-}" \
        app claude-example "${KIND_CLAUDE}" "${GRAFANA_SECRET}" | cluster claude-grafana-other-path)"
expect fail "a Claude agent runner set whose grafana app's token secret isn't { pushed: true }" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(PUSHED_GRAFANA="${PUSHED_GRAFANA_APP/\{ pushed: true \}/\{ external: true \}}" \
        app claude-example "${KIND_CLAUDE}" "${GRAFANA_SECRET}" | cluster claude-grafana-not-pushed)"
expect fail "a Claude agent runner set whose grafana app's token isn't a Viewer's" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(PUSHED_GRAFANA="${PUSHED_GRAFANA_APP/role: Viewer/role: Editor}" \
        app claude-example "${KIND_CLAUDE}" "${GRAFANA_SECRET}" | cluster claude-grafana-editor)"
expect fail "a Claude agent runner set whose grafana app has serviceAccountTokens off" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(PUSHED_GRAFANA="${PUSHED_GRAFANA_APP/enabled: true
        accounts/enabled: false
        accounts}" app claude-example "${KIND_CLAUDE}" "${GRAFANA_SECRET}" | cluster claude-grafana-tokens-off)"
# A { pushed: true } secret needs a mac-k8s whose deploy-apps.sh and apps ResourceSet know the marker, mac-k8s#179
mkdir -p "${work}/mac-k8s-old/bin" "${work}/mac-k8s-old/local-cluster/resourcesets" "${work}/mac-k8s-new/bin" \
    "${work}/mac-k8s-new/local-cluster/resourcesets"
echo 'external' > "${work}/mac-k8s-old/bin/deploy-apps.sh"
echo 'external' > "${work}/mac-k8s-old/local-cluster/resourcesets/apps.yaml"
# A current deploy-apps.sh, which knows { pushed: true } and runs the apps' deploy scripts
echo 'external pushed preScript postScript' > "${work}/mac-k8s-new/bin/deploy-apps.sh"
echo 'external pushed' > "${work}/mac-k8s-new/local-cluster/resourcesets/apps.yaml"
PUSHED_APPS="$(app claude-example "${KIND_CLAUDE}" "${GRAFANA_SECRET}" | cluster claude-pushed-mac-k8s)"
expect pass "a pushed secret with a mac-k8s that knows the marker" env MAC_K8S_DIR="${work}/mac-k8s-new" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "${PUSHED_APPS}"
expect fail "a pushed secret with a mac-k8s that doesn't know the marker" env MAC_K8S_DIR="${work}/mac-k8s-old" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "${PUSHED_APPS}"
if ! grep -q "doesn't know the marker, see pc-dae-gitops/mac-k8s#179" "${work}/output"; then
    echo "FAIL: a pushed secret with a mac-k8s that doesn't know the marker: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "a Claude agent runner set without claude-grafana-viewer-token in runner.envFromSecrets" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${KIND_CLAUDE/${CLAUDE_ENV_FROM}/}" "${GRAFANA_SECRET}" | cluster claude-no-env-from)"
expect fail "a Claude agent runner set without CLAUDE_AGENT_GRAFANA_URL" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${KIND_CLAUDE/${GRAFANA_URL}/}" "${GRAFANA_SECRET}" | cluster claude-no-grafana-url)"
expect fail "a Claude agent runner set with a CLAUDE_AGENT_GRAFANA_URL that isn't a URL" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app claude-example "${KIND_CLAUDE/https:\/\/grafana.example.com/grafana.example.com}" \
        "${GRAFANA_SECRET}" | cluster claude-bad-grafana-url)"
expect fail "a Claude agent runner set with Grafana's ingress and no customCA" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app claude-example "${KIND_CLAUDE/${CUSTOM_CA}/}" "${GRAFANA_SECRET}" | cluster claude-no-ca)"
expect fail "a Claude agent runner set with Grafana's ingress and no CLAUDE_AGENT_GRAFANA_CA_FILE" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${KIND_CLAUDE/${GRAFANA_CA_FILE}/}" "${GRAFANA_SECRET}" | cluster claude-no-ca-file)"
NR_APP="$(app claude-example "${KIND_CLAUDE}" "${GRAFANA_SECRET}")"
expect pass "Claude agent runner sets with New Relic access" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(newrelic <<<"${NR_APP}" | cluster claude-newrelic)"
expect fail "a Claude agent runner set with a New Relic key in the file" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(newrelic NRAK-EXAMPLE <<<"${NR_APP}" | cluster claude-newrelic-literal-key)"
expect fail "a Claude agent runner set with a New Relic region that isn't US or EU" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(newrelic '' APAC <<<"${NR_APP}" | cluster claude-newrelic-region)"
expect fail "a Claude agent runner set without claude-newrelic-api-key in runner.envFromSecrets" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(newrelic <<<"${NR_APP}" |
        yq 'del(.spec.defaultValues.apps[].releases[].values.runner.envFromSecrets[] |
            select(. == "claude-newrelic-api-key"))' | cluster claude-newrelic-env-from)"
NR_TWO="$(yq '.spec.defaultValues.apps += [.spec.defaultValues.apps[0] | .name = "claude-other" |
    .namespace = "claude-other"]' <<<"${NR_APP}")"
expect fail "a Claude agent runner set without New Relic access when another has it" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(NR_APPS='^claude-example$' newrelic <<<"${NR_TWO}" | cluster claude-newrelic-one)"
if ! grep -q "claude-other, release .* has no claude-newrelic-api-key secret" "${work}/output"; then
    echo "FAIL: a Claude agent runner set without New Relic access when another has it: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
# The nr-agent app sends the platform's and the runners' logs, #405: nr_agent <logs YAML> < apps YAML adds an nr-agent
# app whose release's logs values are the argument
function nr_agent() {
    LOGS="$1" yq '.spec.defaultValues.apps += [{"name": "nr-agent", "namespace": "newrelic",
        "source": {"sourceGitServer": "github.com", "sourceGitHubOrg": "pc-dae", "sourceGitHubRepo": "observability",
            "sourceBranch": "main"},
        "releases": [{"name": "nr-agent", "chart": "./newrelic/nr-agent",
            "values": {"logs": (strenv(LOGS) | from_yaml), "nri-bundle": {"global": {"cluster": "example"}}}}]}]'
}
NR_AGENT_BASE="$(app example "")"
# The kind cluster's nr-agent logs.excludeLines, which drop the lines below warn, #405
NR_AGENT_LINES="$(yq -o json -I 0 '.spec.defaultValues.apps[] | select(.name == "nr-agent") | .releases[0].values.logs.excludeLines' \
    "${ROOT_DIR}/local-cluster/apps/inputs/apps.yaml")"
expect pass "an nr-agent release that sends the platform's logs" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(nr_agent "{excludeNamespaces: [kube-public, newrelic, otel], excludeLines: ${NR_AGENT_LINES}}" \
        <<<"${NR_AGENT_BASE}" | cluster nr-agent-logs)"
expect fail "an nr-agent release with the chart's default logs.excludeLines, which send info lines" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(nr_agent '{excludeNamespaces: [newrelic]}' <<<"${NR_AGENT_BASE}" |
        cluster nr-agent-lines-default)"
if ! grep -q "doesn't set logs.excludeLines" "${work}/output"; then
    echo "FAIL: an nr-agent release with the chart's default logs.excludeLines: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
# Only the chart's debug and trace pattern: the info lines are kept
expect fail "an nr-agent release whose logs.excludeLines keep info lines" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(nr_agent "{excludeNamespaces: [newrelic], excludeLines: [$(yq -o json -I 0 '.[0]' <<<"${NR_AGENT_LINES}")]}" \
        <<<"${NR_AGENT_BASE}" | cluster nr-agent-lines-info)"
if ! grep -q "keeps '2026-12-31T12:34:04.275Z \[INFO\]" "${work}/output"; then
    echo "FAIL: an nr-agent release whose logs.excludeLines keep info lines: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
# A case insensitive info word also drops error lines that mention info
expect fail "an nr-agent release whose logs.excludeLines drop error lines" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(nr_agent "{excludeNamespaces: [newrelic], excludeLines: $(yq -o json -I 0 '. + ["(?i)\\sinfo\\s"]' \
        <<<"${NR_AGENT_LINES}")}" <<<"${NR_AGENT_BASE}" | cluster nr-agent-lines-error)"
if ! grep -q "drops '2026-12-31T12:34:04.275Z \[ERROR\] core: failed to get info about the lease'" "${work}/output"; then
    echo "FAIL: an nr-agent release whose logs.excludeLines drop error lines: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "an nr-agent release with the chart's default logs.excludeNamespaces" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(nr_agent '{}' <<<"${NR_AGENT_BASE}" | cluster nr-agent-logs-default)"
expect fail "an nr-agent release that excludes flux-system's logs" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(nr_agent '{excludeNamespaces: [newrelic, flux-system]}' <<<"${NR_AGENT_BASE}" | cluster nr-agent-logs-flux)"
if ! grep -q "logs.excludeNamespaces has flux-system" "${work}/output"; then
    echo "FAIL: an nr-agent release that excludes flux-system's logs: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "an nr-agent release that excludes the claude-* runners' logs" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(nr_agent '{excludeNamespaces: ["claude-*"]}' <<<"${NR_AGENT_BASE}" | cluster nr-agent-logs-claude)"
expect fail "an nr-agent release whose logs.namespaces leaves out the platform" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(nr_agent '{excludeNamespaces: [], namespaces: [voters]}' <<<"${NR_AGENT_BASE}" |
        cluster nr-agent-logs-only)"
# An app with infra, #405: infra_app <namespace> <dependsOn YAML> < apps YAML adds a newrelic app whose infra is
# newrelic/flux in pc-dae/observability, as the kind cluster's
function infra_app() {
    NS="$1" DEPENDS="$2" yq '.spec.defaultValues.apps += [{"name": "newrelic", "namespace": strenv(NS),
        "source": {"sourceGitServer": "github.com", "sourceGitHubOrg": "pc-dae", "sourceGitHubRepo": "observability",
            "sourceBranch": "main"},
        "infra": {"path": "newrelic/flux", "dependsOn": (strenv(DEPENDS) | from_yaml)},
        "secrets": {"tf-vars": {"account_id": "${NEWRELIC_ACCOUNT_ID}", "api_key": "${NEWRELIC_API_KEY}",
            "github_token": "${NEWRELIC_GITHUB_TOKEN}"}}}]'
}
INFRA_BASE="$(app example "")"
expect pass "a kind cluster's app whose infra depends on tofu-controller" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(infra_app newrelic-alerts '[tofu-controller]' <<<"${INFRA_BASE}" | cluster infra-depends)"
expect fail "a kind cluster's app whose infra doesn't depend on tofu-controller" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(infra_app newrelic-alerts '[]' <<<"${INFRA_BASE}" | cluster infra-no-depends)"
if ! grep -q "infra.dependsOn doesn't have tofu-controller" "${work}/output"; then
    echo "FAIL: a kind cluster's app whose infra doesn't depend on tofu-controller: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "an EKS cluster's app whose infra depends on tofu-controller, not core-eks" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(infra_app newrelic-alerts '[tofu-controller]' <<<"${INFRA_BASE}" | cluster infra-eks "" false)"
expect fail "an app with infra and a sourceSecret, which deadlocks the apps ResourceSet" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(infra_app newrelic-alerts '[tofu-controller]' <<<"${INFRA_BASE}" |
        yq '(.spec.defaultValues.apps[] | select(.name == "newrelic") | .source.sourceSecret) = "observability-git-token"' |
        cluster infra-source-secret)"
if ! grep -q "newrelic has infra and source.sourceSecret, observability-git-token" "${work}/output"; then
    echo "FAIL: an app with infra and a sourceSecret: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "a newrelic app whose tf-vars has no github_token, so New Relic's alerts raise no issues" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(infra_app newrelic-alerts '[tofu-controller]' <<<"${INFRA_BASE}" |
        yq 'del(.spec.defaultValues.apps[] | select(.name == "newrelic") | .secrets["tf-vars"].github_token)' |
        cluster newrelic-no-token)"
if ! grep -q "newrelic's tf-vars secret has no github_token" "${work}/output"; then
    echo "FAIL: a newrelic app whose tf-vars has no github_token: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "a newrelic app whose tf-vars github_token is a value, not an environment variable" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(infra_app newrelic-alerts '[tofu-controller]' <<<"${INFRA_BASE}" |
        yq '(.spec.defaultValues.apps[] | select(.name == "newrelic") | .secrets["tf-vars"].github_token) =
            "github_pat_example"' | cluster newrelic-literal-token)"
if ! grep -q "newrelic's tf-vars github_token isn't an environment variable" "${work}/output"; then
    echo "FAIL: a newrelic app whose tf-vars github_token is a value: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "two apps in one namespace" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(infra_app example '[tofu-controller]' <<<"${INFRA_BASE}" | cluster infra-namespace)"
if ! grep -q "more than one app has namespace example, example, newrelic" "${work}/output"; then
    echo "FAIL: two apps in one namespace: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
# The app's infra rendered against a stand-in observability repository, SOURCE_REPOS_DIR: manifests whose variables all
# have values pass, one with a variable with no value, or a missing infra.path, fails. Needs kubeconform's schemas
# infra_source <folder> < manifest: a stand-in newrelic/flux at <folder>/pc-dae/observability/main
function infra_source() {
    local dir="${work}/$1/pc-dae/observability/main/newrelic/flux"
    mkdir -p "${dir}"
    printf 'apiVersion: kustomize.config.k8s.io/v1beta1\nkind: Kustomization\nresources:\n  - infra.yaml\n' \
        > "${dir}/kustomization.yaml"
    cat > "${dir}/infra.yaml"
}
infra_source infra-good <<'MANIFEST'
apiVersion: v1
kind: ConfigMap
metadata:
  name: ${appName}-settings
  namespace: flux-system
data:
  repository: ${GitHubOrg:=example}/${GitHubRepo:=example}
  sources: ${newrelicSources:=nr-agent}
  branch: ${sourceBranch}
MANIFEST
infra_source infra-unset <<'MANIFEST'
apiVersion: v1
kind: ConfigMap
metadata:
  name: ${appName}-settings
  namespace: flux-system
data:
  missing: ${noSuchVariable}
MANIFEST
mkdir -p "${work}/infra-none/pc-dae/observability/main"
infra_app newrelic-alerts '[tofu-controller]' <<<"${INFRA_BASE}" | cluster infra-render > /dev/null
expect pass "an app's infra whose variables all have values" \
    env SOURCE_REPOS_DIR="${work}/infra-good" "${ROOT_DIR}/bin/ci-apps.sh" "${work}/infra-render/apps/inputs/apps.yaml"
expect fail "an app's infra with a variable with no value" \
    env SOURCE_REPOS_DIR="${work}/infra-unset" "${ROOT_DIR}/bin/ci-apps.sh" "${work}/infra-render/apps/inputs/apps.yaml"
if ! grep -q "newrelic's infra, newrelic/flux, has a variable with no value" "${work}/output"; then
    echo "FAIL: an app's infra with a variable with no value: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "an app whose infra.path isn't in its source repository" \
    env SOURCE_REPOS_DIR="${work}/infra-none" "${ROOT_DIR}/bin/ci-apps.sh" "${work}/infra-render/apps/inputs/apps.yaml"
HTTP_CLAUDE="${KIND_CLAUDE/${CUSTOM_CA}/}"
expect pass "a Claude agent runner set with Grafana's Service, over http, and no customCA" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${HTTP_CLAUDE/https:\/\/grafana.example.com/http://grafana.grafana.svc}" \
        "${GRAFANA_SECRET}" | cluster claude-http-grafana)"
# shellcheck disable=SC2016 # Flux's variable, substituted by deploy-apps.sh, not the shell
expect fail "a kind cluster's Claude agent runner set with the target cluster's Grafana" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app claude-example "${KIND_CLAUDE/grafana.example.com/grafana.\${targetDnsSuffix\}}" \
        "${GRAFANA_SECRET}" | cluster claude-target-grafana)"
# A kind cluster's Claude agent runner set with its own Grafana's ingress, which resolves to the Mac's loopback in pods,
# needs a runner.hostAliases entry for it
# shellcheck disable=SC2016 # Flux's variables, substituted by deploy-apps.sh, not the shell
INGRESS_CLAUDE="${KIND_CLAUDE/grafana.example.com/grafana.\${dnsSuffix\}}"
# shellcheck disable=SC2016 # Flux's variables, substituted by deploy-apps.sh, not the shell
HOST_ALIASES='                hostAliases:
                  - ip: ${clusterIP}
                    hostnames:
                      - grafana.${dnsSuffix}'
expect pass "a kind cluster's Claude agent runner set with its own Grafana's ingress and a hostAliases entry for it" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${INGRESS_CLAUDE/${CLAUDE_ENV_FROM}/${HOST_ALIASES}
${CLAUDE_ENV_FROM}}" "${GRAFANA_SECRET}" | cluster claude-ingress-grafana)"
expect fail "a kind cluster's Claude agent runner set with its own Grafana's ingress and no hostAliases" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${INGRESS_CLAUDE}" "${GRAFANA_SECRET}" | cluster claude-ingress-no-aliases)"
expect fail "a kind cluster's Claude agent runner set with its own Grafana's ingress and hostAliases for another host" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${INGRESS_CLAUDE/${CLAUDE_ENV_FROM}/${HOST_ALIASES/grafana./vault.}
${CLAUDE_ENV_FROM}}" "${GRAFANA_SECRET}" | cluster claude-ingress-other-alias)"
# targetReader is optional on a kind cluster, #400: its ExternalSecret never syncs while there is no EKS cluster
expect pass "a kind cluster's Claude agent runner set without targetReader" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(app claude-example "${KIND_CLAUDE/${KIND_TARGET_READER}/}" "${GRAFANA_SECRET}" |
        cluster claude-no-target-reader)"

# A cluster that isn't kind's Claude agent runner set: AWS_REGION, Grafana's Service, and its namespace in the EKS
# config's claude_agent_namespaces
AWS_REGION='                  - name: AWS_REGION
                    value: eu-west-1'
# with BuildKit's CPU limit, which a cluster that isn't kind's BuildKit runner sets need
EKS_RESOURCES="${RESOURCES/enabled: true/enabled: true
                  resources:
                    limits:
                      cpu: 1500m}"
EKS_CLAUDE="${LISTENER}
${EKS_RESOURCES}
${NO_STDOUT_LOG}
${CLAUDE_ENV_FROM}
                extraEnv:
${AWS_REGION}
                  - name: CLAUDE_AGENT_GRAFANA_URL
                    value: http://grafana.grafana.svc"
# eks_config <namespaces>: an EKS config with those claude_agent_namespaces, prints its path
function eks_config() {
    local file="${work}/eks-config-${RANDOM}.yaml"
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: target-config\ndata:\n  claude_agent_namespaces: "%s"\n' \
        "$1" > "${file}"
    echo "${file}"
}
EKS_CLAUDE_APPS="$(app claude-example "${EKS_CLAUDE}" "${GRAFANA_SECRET}" | cluster eks-claude "" false)"
expect pass "a Claude agent runner set on a cluster that isn't kind" env EKS_CONFIG="$(eks_config claude-example)" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "${EKS_CLAUDE_APPS}"
expect pass "a Claude agent runner set on a cluster that isn't kind, with no EKS config" \
    env EKS_CONFIG="${work}/no-eks-config.yaml" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "${EKS_CLAUDE_APPS}"
expect fail "a Claude agent runner set on a cluster that isn't kind without a BuildKit CPU limit" \
    env EKS_CONFIG="$(eks_config claude-example)" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${EKS_CLAUDE/${EKS_RESOURCES}/${RESOURCES}}" "${GRAFANA_SECRET}" |
        cluster eks-claude-no-buildkit-limit "" false)"
expect fail "a Claude agent runner set on a cluster that isn't kind without AWS_REGION" \
    env EKS_CONFIG="$(eks_config claude-example)" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(app claude-example "${EKS_CLAUDE/${AWS_REGION}/}" "${GRAFANA_SECRET}" | cluster eks-claude-no-region "" false)"
expect fail "a Claude agent runner set whose namespace isn't in claude_agent_namespaces" \
    env EKS_CONFIG="$(eks_config "")" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "${EKS_CLAUDE_APPS}"
expect fail "claude_agent_namespaces naming a namespace without a claude-* app" \
    env EKS_CONFIG="$(eks_config "claude-example, example")" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "${EKS_CLAUDE_APPS}"
expect fail "the repository's EKS config without a claude-* app's namespace" \
    env EKS_CONFIG="$(eks_config claude-pc-dae-observability)" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "${ROOT_DIR}/target-cluster/apps/inputs/apps.yaml"

# loki_app <mode> [<scaling YAML, indented for the release's values>]: a pc-dae/observability loki app
function loki_app() {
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
      - name: loki
        namespace: loki
        source:
          sourceGitServer: github.com
          sourceGitHubOrg: pc-dae
          sourceGitHubRepo: observability
          sourceBranch: main
        releases:
          - name: loki
            chart: ./loki/loki
            values:
              mode: $1
${2:-}
APP
}
LOKI_SCALING='              scaling:
                distributed:'
for component in ingester distributor querier queryFrontend queryScheduler indexGateway compactor gateway; do
    LOKI_SCALING+="
                  ${component}:
                    resources: {requests: {cpu: 50m, memory: 64Mi}}"
done
LOKI_SCALING+="
                  patternIngester:
                    resources: {requests: {cpu: 250m, memory: 2Gi}}"
LOKI_LIMITS_YAML='              loki:
                loki:
                  limits_config:
                    ingestion_rate_mb: 16
                    ingestion_burst_size_mb: 32'
LOKI_PATTERN_YAML='                  pattern_ingester:
                    connection_timeout: 15s
                    client_config:
                      remote_timeout: 15s'
LOKI_SCALING+="
${LOKI_LIMITS_YAML}
${LOKI_PATTERN_YAML}"
expect pass "a distributed Loki with every component's requests on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(loki_app distributed "${LOKI_SCALING}" | cluster eks-loki "" false)"
expect fail "a distributed Loki without requests on a cluster that isn't kind" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(loki_app distributed | cluster eks-loki-none "" false)"
expect fail "a distributed Loki without the ingesters' requests on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed "$(sed '/ingester:$/,+1d' <<<"${LOKI_SCALING}")" | cluster eks-loki-no-ingester "" false)"
expect fail "a distributed Loki without the gateway's memory request on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed "$(sed '/gateway:$/{n;s/, memory: 64Mi//}' <<<"${LOKI_SCALING}")" |
        cluster eks-loki-no-gateway-memory "" false)"
expect fail "a distributed Loki with the pattern ingester's CPU request under 250m on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed "${LOKI_SCALING/cpu: 250m, memory: 2Gi/cpu: 50m, memory: 2Gi}" |
        cluster eks-loki-pattern-cpu "" false)"
expect fail "a distributed Loki with the pattern ingester's memory request under 2Gi on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed "${LOKI_SCALING/cpu: 250m, memory: 2Gi/cpu: 250m, memory: 2000Mi}" |
        cluster eks-loki-pattern-memory "" false)"
expect pass "a distributed Loki with the pattern ingester's requests as 0.5 CPU and 2147483648 bytes" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed "${LOKI_SCALING/cpu: 250m, memory: 2Gi/cpu: 0.5, memory: 2147483648}" |
        cluster eks-loki-pattern-units "" false)"
expect fail "a distributed Loki without ingestion limits on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed "$(sed '/limits_config:/,/ingestion_burst_size_mb/d' <<<"${LOKI_SCALING}")" |
        cluster eks-loki-no-limits "" false)"
expect fail "a distributed Loki with Loki's default ingestion rate on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed "${LOKI_SCALING/ingestion_rate_mb: 16/ingestion_rate_mb: 4}" |
        cluster eks-loki-default-rate "" false)"
expect fail "a distributed Loki without an ingestion burst on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed "$(sed '/ingestion_burst_size_mb/d' <<<"${LOKI_SCALING}")" |
        cluster eks-loki-no-burst "" false)"
expect fail "a distributed Loki without pattern ingester timeouts on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed "${LOKI_SCALING%%"${LOKI_PATTERN_YAML}"}" | cluster eks-loki-no-pattern-timeouts "" false)"
expect fail "a distributed Loki with Loki's default pattern ingester connection timeout on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed "${LOKI_SCALING/connection_timeout: 15s/connection_timeout: 2s}" |
        cluster eks-loki-default-pattern-timeout "" false)"
expect fail "a distributed Loki with a pattern ingester client timeout that isn't a duration on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed "${LOKI_SCALING/remote_timeout: 15s/remote_timeout: 15}" |
        cluster eks-loki-bad-pattern-client-timeout "" false)"
expect pass "a distributed Loki with a pattern ingester timeout in minutes on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed "${LOKI_SCALING/connection_timeout: 15s/connection_timeout: 1m}" |
        cluster eks-loki-pattern-timeout-minutes "" false)"
expect pass "a distributed Loki that disables the pattern ingester, without its timeouts, on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed "${LOKI_SCALING%%"${LOKI_PATTERN_YAML}"}
                  pattern_ingester:
                    enabled: false" | cluster eks-loki-no-pattern-ingester "" false)"
expect pass "a kind cluster's distributed Loki without requests" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed "${LOKI_LIMITS_YAML}" | cluster kind-loki)"
expect pass "a monolithic Loki without component requests on a cluster that isn't kind" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(loki_app monolithic "${LOKI_LIMITS_YAML}" | cluster eks-loki-monolithic "" false)"
LOKI_NO_PATTERN_YAML='                  pattern_ingester:
                    enabled: false'
LOKI_KIND_YAML="${LOKI_LIMITS_YAML}
${LOKI_NO_PATTERN_YAML}"
expect pass "a kind cluster's monolithic Loki with ingestion limits and without the pattern ingester" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(loki_app monolithic "${LOKI_KIND_YAML}" | cluster kind-loki-monolithic)"
expect fail "a kind cluster's monolithic Loki without ingestion limits" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app monolithic "              loki:
                loki:
${LOKI_NO_PATTERN_YAML}" | cluster kind-loki-monolithic-no-limits)"
expect fail "a kind cluster's monolithic Loki with Loki's default ingestion rate" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(loki_app monolithic "${LOKI_KIND_YAML/ingestion_rate_mb: 16/ingestion_rate_mb: 4}" |
        cluster kind-loki-monolithic-default-rate)"
expect fail "a kind cluster's monolithic Loki that doesn't set pattern_ingester.enabled" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(loki_app monolithic "${LOKI_LIMITS_YAML}" | cluster kind-loki-monolithic-pattern-default)"
expect fail "a kind cluster's monolithic Loki with the pattern ingester enabled" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(loki_app monolithic "${LOKI_KIND_YAML/enabled: false/enabled: true}" |
        cluster kind-loki-monolithic-pattern-on)"
expect fail "a kind cluster's monolithic Loki with the pattern ingester's 1h retention and 15m chunks, issue #291" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(loki_app monolithic "${LOKI_KIND_YAML/enabled: false/retain_for: 1h
                    max_chunk_age: 15m}" | cluster kind-loki-monolithic-pattern-retain)"
expect fail "a kind cluster's Loki with the default mode, monolithic, and the pattern ingester" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(loki_app monolithic "${LOKI_LIMITS_YAML}" | sed '/mode: monolithic/d' |
        cluster kind-loki-default-mode)"
expect pass "a monolithic Loki with the pattern ingester on a cluster that isn't kind" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(loki_app monolithic "${LOKI_LIMITS_YAML}" | cluster eks-loki-monolithic-pattern "" false)"
expect fail "a kind cluster's distributed Loki without ingestion limits" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(loki_app distributed | cluster kind-loki-no-limits)"
expect fail "a monolithic Loki without ingestion limits on a cluster that isn't kind" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(loki_app monolithic | cluster eks-loki-monolithic-no-limits "" false)"

# obs_app <app> <chart> [<values YAML, indented for the release's values>]: a pc-dae/observability app, in the namespace
# and with a release called <app>
function obs_app() {
    local values="${3:-}"
    [[ -n "${values}" ]] || values='              {}'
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
        source:
          sourceGitServer: github.com
          sourceGitHubOrg: pc-dae
          sourceGitHubRepo: observability
          sourceBranch: main
        releases:
          - name: $1
            chart: $2
            values:
${values}
APP
}
# MIMIR_MONOLITHIC: a monolithic mimir release's values, with GOMEMLIMIT below KubeContainerMemoryHigh's threshold
MIMIR_MONOLITHIC='              mode: monolithic
              monolithic:
                resources:
                  limits:
                    memory: 3Gi
                goMemLimitPercentage: 40
                storage:
                  storageClass: local-node
                  persistentVolumeClaimRetentionPolicy:
                    whenDeleted: Delete'
expect pass "a kind cluster's monolithic mimir release" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(obs_app mimir ./mimir/mimir "${MIMIR_MONOLITHIC}" | cluster kind-mimir-monolithic)"
# The Go GC lets the heap grow to GOMEMLIMIT, with the chart's 85% Mimir sat above KubeContainerMemoryHigh's 70%,
# aws-eks-voters#281
expect fail "a monolithic mimir release with the chart's default GOMEMLIMIT" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(obs_app mimir ./mimir/mimir '              mode: monolithic' | cluster kind-mimir-default-gomem)"
if ! grep -q "mimir, release mimir's monolithic.goMemLimitPercentage 85 is above 65" "${work}/output"; then
    echo "FAIL: a monolithic mimir release with the chart's default GOMEMLIMIT: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "a monolithic mimir release with GOMEMLIMIT at the alert's threshold" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(obs_app mimir ./mimir/mimir '              mode: monolithic
              monolithic:
                goMemLimitPercentage: 70' | cluster kind-mimir-gomem-alert)"
expect pass "a monolithic mimir release with GOMEMLIMIT 5 below the alert's threshold" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(obs_app mimir ./mimir/mimir '              mode: monolithic
              monolithic:
                resources:
                  limits:
                    memory: 10Gi
                goMemLimitPercentage: 65
                storage:
                  storageClass: local-node
                  persistentVolumeClaimRetentionPolicy:
                    whenDeleted: Delete' | cluster kind-mimir-gomem-65)"
expect pass "a monolithic mimir release without GOMEMLIMIT" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(obs_app mimir ./mimir/mimir '              mode: monolithic
              monolithic:
                goMemLimitPercentage: 0
                storage:
                  storageClass: local-node
                  persistentVolumeClaimRetentionPolicy:
                    whenDeleted: Delete' | cluster kind-mimir-no-gomem)"
# Mimir's working set is its Go memory and its page cache, so at 2Gi with GOMEMLIMIT 60%, 206MiB below the threshold,
# it fired KubeContainerMemoryHigh, aws-eks-voters#368
expect fail "a monolithic mimir release with GOMEMLIMIT less than 512MiB below the alert's threshold" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(obs_app mimir ./mimir/mimir '              mode: monolithic
              monolithic:
                resources:
                  limits:
                    memory: 2Gi
                goMemLimitPercentage: 60
                storage:
                  storageClass: local-node
                  persistentVolumeClaimRetentionPolicy:
                    whenDeleted: Delete' | cluster kind-mimir-gomem-cache)"
if ! grep -q "mimir, release mimir's GOMEMLIMIT, 60% of its 2Gi memory limit, 1228MiB, is less than 512MiB below" \
    "${work}/output"; then
    echo "FAIL: a monolithic mimir release with GOMEMLIMIT less than 512MiB below the alert's threshold: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
# The chart's 2Gi limit when the release doesn't set one
expect fail "a monolithic mimir release with GOMEMLIMIT 60% of the chart's default limit" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(obs_app mimir ./mimir/mimir '              mode: monolithic
              monolithic:
                goMemLimitPercentage: 60
                storage:
                  storageClass: local-node
                  persistentVolumeClaimRetentionPolicy:
                    whenDeleted: Delete' | cluster kind-mimir-gomem-default-limit)"
expect pass "a monolithic mimir release with GOMEMLIMIT 40% of the chart's default limit" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(obs_app mimir ./mimir/mimir '              mode: monolithic
              monolithic:
                goMemLimitPercentage: 40
                storage:
                  storageClass: local-node
                  persistentVolumeClaimRetentionPolicy:
                    whenDeleted: Delete' | cluster kind-mimir-gomem-40)"
expect fail "a monolithic mimir release with a memory limit that isn't a quantity" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(obs_app mimir ./mimir/mimir '              mode: monolithic
              monolithic:
                resources:
                  limits:
                    memory: lots
                goMemLimitPercentage: 40
                storage:
                  storageClass: local-node
                  persistentVolumeClaimRetentionPolicy:
                    whenDeleted: Delete' | cluster kind-mimir-bad-limit)"
expect fail "a monolithic mimir release with a GOMEMLIMIT percentage that isn't a number" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(obs_app mimir ./mimir/mimir '              mode: monolithic
              monolithic:
                goMemLimitPercentage: "60%"' | cluster kind-mimir-gomem-string)"
# On standard, the Mac's file sharing, Mimir's filesystem bucket can't set its checksum xattr, so no block is shipped,
# aws-eks-voters#290
expect fail "a kind cluster's monolithic mimir release on the default storage class" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(obs_app mimir ./mimir/mimir '              mode: monolithic
              monolithic:
                goMemLimitPercentage: 60' | cluster kind-mimir-default-storage)"
if ! grep -q "mimir, release mimir doesn't set monolithic.storage.storageClass: local-node" "${work}/output"; then
    echo "FAIL: a kind cluster's monolithic mimir release on the default storage class: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
# The orchestrator can delete the StatefulSet but not a PVC, so only whenDeleted: Delete lets it replace Mimir's volume,
# aws-eks-voters#290
expect fail "a kind cluster's monolithic mimir release that keeps its PVC when deleted" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(obs_app mimir ./mimir/mimir '              mode: monolithic
              monolithic:
                goMemLimitPercentage: 60
                storage:
                  storageClass: local-node' | cluster kind-mimir-retain)"
if ! grep -q "mimir, release mimir doesn't set monolithic.storage.persistentVolumeClaimRetentionPolicy.whenDeleted: Delete" \
    "${work}/output"; then
    echo "FAIL: a kind cluster's monolithic mimir release that keeps its PVC when deleted: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "a kind cluster's monolithic mimir release with whenDeleted: Retain" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(obs_app mimir ./mimir/mimir '              mode: monolithic
              monolithic:
                goMemLimitPercentage: 60
                storage:
                  storageClass: local-node
                  persistentVolumeClaimRetentionPolicy:
                    whenDeleted: Retain' | cluster kind-mimir-retain-explicit)"
expect fail "a kind cluster's monolithic mimir release on standard" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(obs_app mimir ./mimir/mimir '              mode: monolithic
              monolithic:
                goMemLimitPercentage: 60
                storage:
                  storageClass: standard' | cluster kind-mimir-standard)"
expect pass "a monolithic mimir release on the default storage class on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(obs_app mimir ./mimir/mimir '              mode: monolithic
              monolithic:
                goMemLimitPercentage: 40' | cluster eks-mimir-monolithic "" false)"
expect fail "a kind cluster's distributed mimir release" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(obs_app mimir ./mimir/mimir '              mode: distributed' | cluster kind-mimir-distributed)"
expect fail "a kind cluster's mimir release without mode, the chart's default is distributed" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(obs_app mimir ./mimir/mimir | cluster kind-mimir-no-mode)"
expect pass "a distributed mimir release on a cluster that isn't kind" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(obs_app mimir ./mimir/mimir '              mode: distributed' | cluster eks-mimir-distributed "" false)"
expect fail "a kind cluster's victoria-metrics chart release" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(obs_app metrics ./victoria-metrics/victoria-metrics '              mode: single' | cluster kind-vm-chart)"
expect fail "a kind cluster's victoria-metrics app" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(obs_app victoria-metrics ./other/chart | cluster kind-vm-app)"
expect pass "a victoria-metrics app on a cluster that isn't kind" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(obs_app victoria-metrics ./victoria-metrics/victoria-metrics '              mode: single' |
        cluster eks-vm "" false)"

# A monolithic mimir release rendered against a stand-in observability repository, SOURCE_REPOS_DIR: a chart that
# renders the StatefulSet mimir and the Service mimir-gateway passes, one that ignores mode and renders a HelmRelease of
# mimir-distributed, as an observability main older than its mimir chart 0.2.0 does, fails. Needs kubeconform's
# schemas, from the network
# mimir_chart <folder> <template>: a stand-in mimir chart, ./mimir/mimir, at <folder>/pc-dae/observability/main
function mimir_chart() {
    local chart="${work}/$1/pc-dae/observability/main/mimir/mimir"
    mkdir -p "${chart}/templates"
    printf 'apiVersion: v2\nname: mimir\nversion: 0.1.0\n' > "${chart}/Chart.yaml"
    echo 'mode: distributed' > "${chart}/values.yaml"
    cat > "${chart}/templates/mimir.yaml"
}
mimir_chart mimir-new <<'CHART'
apiVersion: v1
kind: Service
metadata:
  name: mimir-gateway
spec:
  selector:
    app.kubernetes.io/name: mimir
  ports:
    - port: 80
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: mimir
spec:
  serviceName: mimir-gateway
  selector:
    matchLabels:
      app.kubernetes.io/name: mimir
  template:
    metadata:
      labels:
        app.kubernetes.io/name: mimir
    spec:
      containers:
        - name: mimir
          image: grafana/mimir:3.2.7
          env:
            - name: GOMEMLIMIT
              value: {{ .Values.gomemlimit | default "1228MiB" }}
          resources:
            limits:
              memory: {{ .Values.monolithic.resources.limits.memory }}
  {{- if not .Values.noretention }}
  {{- with .Values.monolithic.storage.persistentVolumeClaimRetentionPolicy }}
  persistentVolumeClaimRetentionPolicy:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- end }}
  volumeClaimTemplates:
    - metadata:
        name: data
      spec:
        accessModes: [ReadWriteOnce]
        storageClassName: {{ .Values.storageclass | default .Values.monolithic.storage.storageClass }}
        resources:
          requests:
            storage: 10Gi
CHART
mimir_chart mimir-old <<'CHART'
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: mimir-upstream
spec:
  interval: 10m
  chart:
    spec:
      chart: mimir-distributed
      version: 6.2.3
      sourceRef:
        kind: GitRepository
        name: mimir
CHART
obs_app mimir ./mimir/mimir "${MIMIR_MONOLITHIC}" | cluster mimir-render > /dev/null
expect pass "a monolithic mimir release whose chart renders the StatefulSet mimir" \
    env SOURCE_REPOS_DIR="${work}/mimir-new" "${ROOT_DIR}/bin/ci-apps.sh" "${work}/mimir-render/apps/inputs/apps.yaml"
expect fail "a monolithic mimir release whose chart renders a HelmRelease of mimir-distributed" \
    env SOURCE_REPOS_DIR="${work}/mimir-old" "${ROOT_DIR}/bin/ci-apps.sh" "${work}/mimir-render/apps/inputs/apps.yaml"
if ! grep -q "renders a HelmRelease of mimir-distributed" "${work}/output"; then
    echo "FAIL: a monolithic mimir release whose chart renders mimir-distributed: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
# A chart that renders a storage class other than monolithic.storage.storageClass, local-node, aws-eks-voters#290
obs_app mimir ./mimir/mimir "${MIMIR_MONOLITHIC}
              storageclass: standard" | cluster mimir-render-storage > /dev/null
expect fail "a monolithic mimir release whose chart renders another storage class" \
    env SOURCE_REPOS_DIR="${work}/mimir-new" "${ROOT_DIR}/bin/ci-apps.sh" \
    "${work}/mimir-render-storage/apps/inputs/apps.yaml"
if ! grep -q "Mimir's data volume claim's storage class is standard, not monolithic.storage.storageClass local-node" \
    "${work}/output"; then
    echo "FAIL: a monolithic mimir release whose chart renders another storage class: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
# A chart that doesn't render the persistentVolumeClaimRetentionPolicy, as an observability mimir chart older than 0.3.0,
# aws-eks-voters#290
obs_app mimir ./mimir/mimir "${MIMIR_MONOLITHIC}
              noretention: true" | cluster mimir-render-retention > /dev/null
expect fail "a monolithic mimir release whose chart doesn't render its persistentVolumeClaimRetentionPolicy" \
    env SOURCE_REPOS_DIR="${work}/mimir-new" "${ROOT_DIR}/bin/ci-apps.sh" \
    "${work}/mimir-render-retention/apps/inputs/apps.yaml"
if ! grep -q "the mimir StatefulSet's persistentVolumeClaimRetentionPolicy is {}, not" "${work}/output"; then
    echo "FAIL: a monolithic mimir release whose chart doesn't render its retention policy: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
# A chart that renders a GOMEMLIMIT other than monolithic.goMemLimitPercentage of the memory limit, 40% of 3Gi
printf '              gomemlimit: 1740MiB\n' >> "${work}/mimir-render/apps/inputs/apps.yaml"
expect fail "a monolithic mimir release whose chart renders another GOMEMLIMIT" \
    env SOURCE_REPOS_DIR="${work}/mimir-new" "${ROOT_DIR}/bin/ci-apps.sh" "${work}/mimir-render/apps/inputs/apps.yaml"
if ! grep -q "Mimir's GOMEMLIMIT 1740MiB isn't monolithic.goMemLimitPercentage 40% of its memory limit 3Gi, 1228MiB" \
    "${work}/output"; then
    echo "FAIL: a monolithic mimir release whose chart renders another GOMEMLIMIT: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi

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

# The observability grafana release must turn on alerting.github and alerting.rules, so the cluster's alerts raise
# issues here
# grafana_app <alerting values>: an apps.yaml with the observability grafana app and those values
function grafana_app() {
    cat <<APPS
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
          sourceGitHubRepo: observability
        releases:
          - name: grafana
            chart: ./grafana/grafana
            values:
$1
APPS
}
GRAFANA_GITHUB='              alerting:
                github:
                  enabled: true'
GRAFANA_RULES='                rules:
                  enabled: true'
# On a kind cluster it must also keep Grafana's database, with its alert state, on a volume, issue #268
GRAFANA_PERSISTENCE='              grafana:
                persistence:
                  enabled: true'
expect pass "a grafana release with GitHub alerting and alert rules" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(grafana_app "${GRAFANA_GITHUB}
${GRAFANA_RULES}
${GRAFANA_PERSISTENCE}" | cluster grafana-alerting)"
expect fail "a kind cluster's grafana release without persistence" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(grafana_app "${GRAFANA_GITHUB}
${GRAFANA_RULES}" | cluster kind-grafana-no-persistence)"
if ! grep -q "grafana, release grafana doesn't set grafana.persistence.enabled: true" "${work}/output"; then
    echo "FAIL: a kind cluster's grafana release without persistence: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "a kind cluster's grafana release with persistence off" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(grafana_app "${GRAFANA_GITHUB}
${GRAFANA_RULES}
${GRAFANA_PERSISTENCE/true/false}" | cluster kind-grafana-persistence-off)"
expect pass "a grafana release without persistence on a cluster that isn't kind" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(grafana_app "${GRAFANA_GITHUB}
${GRAFANA_RULES}" | cluster eks-grafana-no-persistence "" false)"
expect fail "a grafana release without alerting" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(grafana_app '              datasources: {}' | cluster grafana-no-alerting)"
if ! grep -q "grafana, release grafana doesn't turn on both alerting.github.enabled and alerting.rules.enabled" \
    "${work}/output"; then
    echo "FAIL: a grafana release without alerting: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "a grafana release with GitHub alerting but no alert rules" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(grafana_app "${GRAFANA_GITHUB}" | cluster grafana-no-rules)"
expect fail "a grafana release with alert rules but no GitHub alerting" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(grafana_app "              alerting:
${GRAFANA_RULES}" | cluster grafana-no-github)"

# An otel gateway release that tunes its memory must keep GOMEMLIMIT at or below the memory_limiter's soft limit,
# aws-eks-voters#158
# gateway_app <values>: an apps.yaml with the observability otel app's gateway release and those values
function gateway_app() {
    cat <<APPS
apiVersion: fluxcd.controlplane.io/v1
kind: ResourceSetInputProvider
metadata:
  name: apps
  namespace: flux-system
spec:
  type: Static
  defaultValues:
    apps:
      - name: otel
        namespace: otel
        source:
          sourceGitServer: github.com
          sourceGitHubOrg: example
          sourceGitHubRepo: observability
        releases:
          - name: otel-gateway
            chart: ./otel/gateway/collector
            values:
$1
APPS
}
expect pass "an otel gateway that doesn't tune its memory" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(gateway_app '              replicas: 1' | cluster gateway-defaults)"
expect pass "an otel gateway with GOMEMLIMIT below the soft limit and the alert's threshold" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(gateway_app '              memoryLimiter:
                spikeLimitPercentage: 5
              goMemLimitPercentage: 60' | cluster gateway-tuned)"
expect pass "an otel gateway with GOMEMLIMIT at the soft limit, 5 below the alert's threshold" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(gateway_app '              memoryLimiter:
                spikeLimitPercentage: 10
              goMemLimitPercentage: 65' | cluster gateway-at-soft)"
# The Go GC lets the heap grow to GOMEMLIMIT, at KubeContainerMemoryHigh's 70% the alert fires, aws-eks-voters#244
expect fail "an otel gateway with GOMEMLIMIT at the alert's threshold" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(gateway_app '              memoryLimiter:
                spikeLimitPercentage: 5
              goMemLimitPercentage: 70' | cluster gateway-at-alert)"
if ! grep -q "otel, release otel-gateway's goMemLimitPercentage 70 is above 65, less than 5 below KubeContainerMemoryHigh" \
    "${work}/output"; then
    echo "FAIL: an otel gateway with GOMEMLIMIT at the alert's threshold: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect pass "an otel gateway without GOMEMLIMIT" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(gateway_app '              goMemLimitPercentage: 0' | cluster gateway-no-gomemlimit)"
expect fail "an otel gateway with the default GOMEMLIMIT above the soft limit" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(gateway_app '              memoryLimiter:
                spikeLimitPercentage: 15' | cluster gateway-default-gomemlimit)"
if ! grep -q "otel, release otel-gateway's goMemLimitPercentage 80 is above the memory_limiter's soft limit" \
    "${work}/output"; then
    echo "FAIL: an otel gateway with the default GOMEMLIMIT above the soft limit: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "an otel gateway with GOMEMLIMIT above a lowered soft limit" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(gateway_app '              memoryLimiter:
                limitPercentage: 60
                spikeLimitPercentage: 10
              goMemLimitPercentage: 70' | cluster gateway-high-gomemlimit)"
expect fail "an otel gateway with a spike limit not below its limit" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(gateway_app '              memoryLimiter:
                limitPercentage: 50
                spikeLimitPercentage: 50
              goMemLimitPercentage: 0' | cluster gateway-spike)"
expect fail "an otel gateway with a percentage that isn't a number" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(gateway_app '              goMemLimitPercentage: "70%"' | cluster gateway-not-number)"

# An otel gateway release that turns on pprof must keep its unauthenticated endpoint on the loopback interface,
# aws-eks-voters#235. An explicit localhost:<port> is left out, the local registry check above takes it for a registry
expect pass "an otel gateway with pprof on the chart's default endpoint" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(gateway_app '              pprof:
                enabled: true' | cluster gateway-pprof-default)"
expect pass "an otel gateway with pprof on 127.0.0.1" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(gateway_app '              pprof:
                enabled: true
                endpoint: 127.0.0.1:6060' | cluster gateway-pprof-loopback)"
expect pass "an otel gateway with pprof off on any endpoint" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(gateway_app '              pprof:
                enabled: false
                endpoint: 0.0.0.0:1777' | cluster gateway-pprof-off)"
expect fail "an otel gateway with pprof on every interface" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(gateway_app '              pprof:
                enabled: true
                endpoint: 0.0.0.0:1777' | cluster gateway-pprof-open)"
if ! grep -q "otel, release otel-gateway's pprof.endpoint 0.0.0.0:1777 isn't on the loopback interface" \
    "${work}/output"; then
    echo "FAIL: an otel gateway with pprof on every interface: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "an otel gateway with pprof on a port only" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(gateway_app '              pprof:
                enabled: true
                endpoint: :1777' | cluster gateway-pprof-port)"

# bin/ci-apps-restored.sh: the commented out apps, restored, with the policy checks only, which need no network
# commented <app line>...: an apps.yaml with "apps: []" and a commented out list
function commented() {
    printf '%s\n' 'apiVersion: fluxcd.controlplane.io/v1' 'kind: ResourceSetInputProvider' 'metadata:' '  name: apps' \
        '  namespace: flux-system' 'spec:' '  type: Static' '  defaultValues:' '    apps: []' '#    apps:' "$@"
}
expect pass "the repository's commented out apps" "${ROOT_DIR}/bin/ci-apps-restored.sh" --policy-only
# The App IDs are empty in the cluster-config until setup.sh writes them, the restored copy gets test numbers
# shellcheck disable=SC2016 # the variables are for Flux to substitute
restores="$(commented '#      - name: example' '#        namespace: example' '#        releases:' \
    '#          - name: example' '#            values:' '#              appId: "${claudeMonAppId}"' \
    '#              installationId: "${claudeMonAppInstallId}"' '#              clusters:' \
    '#                - ${clusterName}' | cluster restores)"
printf '  claudeMonAppId: ""\n  claudeMonAppInstallId: ""\n' >> "${work}/restores/flux/cluster-config.yaml"
expect pass "commented out apps that restore, with empty App IDs in the cluster-config" \
    "${ROOT_DIR}/bin/ci-apps-restored.sh" --policy-only "${restores}"
if [[ "$(yq -r '.data.claudeMonAppId' "${work}/restores/flux/cluster-config.yaml")" != "" ]]; then
    echo "FAIL: bin/ci-apps-restored.sh changed the cluster's own cluster-config" >&2
    failures=$((failures + 1))
fi
# shellcheck disable=SC2016 # the variable is for Flux to substitute
expect fail "commented out apps that aren't valid YAML once restored" "${ROOT_DIR}/bin/ci-apps-restored.sh" \
    --policy-only "$(commented '#      - name: example' '#        namespace: example' '#        releases:' \
        '#          - name: example' '#            values:' '#              clusters: [${clusterName}]' |
        cluster flow-list)"
expect fail "commented out apps that break a policy" "${ROOT_DIR}/bin/ci-apps-restored.sh" --policy-only \
    "$(app example "${BUILDKIT}" | sed -e 's/^    apps:$/    apps: []\n#    apps:/' \
        -e '/^      /s/^/#/' | cluster restored-buildkit)"
if [[ "$(grep -c '^#' "${work}/restored-buildkit/apps/inputs/apps.yaml")" -lt 5 ]]; then
    echo "FAIL: the commented out apps that break a policy aren't commented out" >&2
    failures=$((failures + 1))
fi

# The claude-orchestrator app and the Claude agent runner sets' sessionStore, on samples made from the kind and EKS
# clusters' apps: at most one in a cluster, runnerPrefix local on a kind cluster and the Claude agent runner sets'
# prefix, aws, on the EKS cluster, mac-k8s's chart declaring it, its GitHub App from environment variables, its repositories the claude-* apps'
# namespaces, and each claude-* runner set with sessionStore on, at its Service, in its repositories, or off without it
LOCAL_APPS="${ROOT_DIR}/local-cluster/apps/inputs/apps.yaml"
TARGET_APPS="${ROOT_DIR}/target-cluster/apps/inputs/apps.yaml"
ORCHESTRATOR='.spec.defaultValues.apps[] | select(.name == "claude-orchestrator")'
VOTERS_RUNNER='.spec.defaultValues.apps[] | select(.name == "claude-pc-dae-voters-voters") | .releases[0].values'
ONLY_ORCHESTRATOR='.spec.defaultValues.apps |= map(select(.name == "claude-orchestrator")) |
    (.spec.defaultValues.apps[0].releases[0].values.config.repositories = []) |
    del(.spec.defaultValues.apps[0].releases[0].values.config.dailyReview)'
expect pass "the kind cluster's claude-orchestrator and session store" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(cluster orchestrator < "${LOCAL_APPS}")"
expect pass "a claude-orchestrator app alone on a kind cluster" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "${ONLY_ORCHESTRATOR}" "${LOCAL_APPS}" | cluster orchestrator-alone)"
expect pass "the EKS cluster's claude-orchestrator and session store" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(cluster orchestrator-eks "" false < "${TARGET_APPS}")"
expect fail "a claude-orchestrator app with runnerPrefix local on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "${ONLY_ORCHESTRATOR}" "${LOCAL_APPS}" | cluster orchestrator-eks-local "" false)"
expect fail "a claude-orchestrator app without runnerPrefix on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | .releases[0].values.config) |= del(.runnerPrefix)" "${TARGET_APPS}" |
        cluster orchestrator-eks-no-prefix "" false)"
expect fail "a claude-orchestrator app whose runnerPrefix isn't its Claude agent runner sets' prefix" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.runnerPrefix) = \"gcp\"" "${TARGET_APPS}" |
        cluster orchestrator-eks-other-prefix "" false)"
expect fail "a claude-orchestrator app with runnerPrefix aws on a kind cluster" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.runnerPrefix) = \"aws\"" "${LOCAL_APPS}" |
        cluster orchestrator-kind-aws)"
expect fail "a claude-orchestrator app without runnerPrefix on a kind cluster" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | .releases[0].values.config) |= del(.runnerPrefix)" "${LOCAL_APPS}" |
        cluster orchestrator-kind-no-prefix)"
# On a kind cluster config.contextBundle.cluster must be a variable, so the alert context bundle gathers the cluster
# sections, issue #516
expect fail "a claude-orchestrator app without contextBundle.cluster on a kind cluster" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | .releases[0].values.config) |= del(.contextBundle)" "${LOCAL_APPS}" |
        cluster orchestrator-kind-no-bundle-cluster)"
expect fail "a claude-orchestrator app with a literal contextBundle.cluster on a kind cluster" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.contextBundle.cluster) = \"k8s-test\"" "${LOCAL_APPS}" |
        cluster orchestrator-kind-literal-bundle-cluster)"
# config.dryRun, when set, must be a boolean, the kind cluster's is false, so its server acts
[[ "$(yq "${ORCHESTRATOR} | .releases[0].values.config.dryRun" "${LOCAL_APPS}")" == "false" ]] ||
    { echo "FAIL: the kind cluster's claude-orchestrator isn't active, config.dryRun isn't false" >&2; failures=$((failures + 1)); }
expect pass "a claude-orchestrator app with dryRun true" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.dryRun) = true" "${LOCAL_APPS}" | cluster orchestrator-dry-run)"
expect pass "a claude-orchestrator app without dryRun" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | .releases[0].values.config) |= del(.dryRun)" "${LOCAL_APPS}" | cluster orchestrator-no-dry-run)"
expect fail "a claude-orchestrator app whose dryRun is the string \"false\"" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.dryRun) = \"false\"" "${LOCAL_APPS}" |
        cluster orchestrator-dry-run-string)"
# mac-k8s's chart must declare config.runnerPrefix, a server without it would manage every repository
mkdir -p "${work}/mac-k8s-new/local-cluster/apps/claude-orchestrator/chart" \
    "${work}/mac-k8s-old/local-cluster/apps/claude-orchestrator/chart"
printf 'config:\n  dryRun: true\n  runnerPrefix: local\n  actions:\n    enabled: false\n' \
    > "${work}/mac-k8s-new/local-cluster/apps/claude-orchestrator/chart/values.yaml"
printf 'config:\n  dryRun: true\n' > "${work}/mac-k8s-old/local-cluster/apps/claude-orchestrator/chart/values.yaml"
expect pass "claude-orchestrator with a mac-k8s chart that declares config.runnerPrefix" \
    env MAC_K8S_DIR="${work}/mac-k8s-new" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(cluster orchestrator-eks-new-chart "" false < "${TARGET_APPS}")"
expect fail "claude-orchestrator with a mac-k8s chart that doesn't declare config.runnerPrefix" \
    env MAC_K8S_DIR="${work}/mac-k8s-old" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(cluster orchestrator-eks-old-chart "" false < "${TARGET_APPS}")"
# The recovery actions API, issue #230: both clusters' servers have it on, in a dry run until its notices are checked,
# with booleans, the chart's admission policy, the system's and Flux's namespaces denied, and a chart that declares it
for apps in "${LOCAL_APPS}" "${TARGET_APPS}"; do
    [[ "$(yq "${ORCHESTRATOR} | .releases[0].values.config.actions.enabled" "${apps}")" == "true" ]] ||
        { echo "FAIL: ${apps}'s claude-orchestrator hasn't config.actions.enabled true" >&2; failures=$((failures + 1)); }
done
mkdir -p "${work}/mac-k8s-no-actions/local-cluster/apps/claude-orchestrator/chart"
printf 'config:\n  dryRun: true\n  runnerPrefix: local\n' \
    > "${work}/mac-k8s-no-actions/local-cluster/apps/claude-orchestrator/chart/values.yaml"
expect fail "claude-orchestrator with actions on and a mac-k8s chart that doesn't declare config.actions" \
    env MAC_K8S_DIR="${work}/mac-k8s-no-actions" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(cluster orchestrator-eks-no-actions-chart "" false < "${TARGET_APPS}")"
expect pass "claude-orchestrator with actions off and a mac-k8s chart that doesn't declare config.actions" \
    env MAC_K8S_DIR="${work}/mac-k8s-no-actions" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.actions.enabled) = false" "${TARGET_APPS}" |
        cluster orchestrator-eks-actions-off "" false)"
expect pass "a claude-orchestrator app without config.actions" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | .releases[0].values.config) |= del(.actions)" "${LOCAL_APPS}" |
        cluster orchestrator-no-actions)"
expect pass "a claude-orchestrator app with actions dryRun false" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.actions.dryRun) = false" "${LOCAL_APPS}" |
        cluster orchestrator-actions-live)"
expect fail "a claude-orchestrator app whose actions.enabled is the string \"true\"" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.actions.enabled) = \"true\"" "${LOCAL_APPS}" |
        cluster orchestrator-actions-string)"
expect fail "a claude-orchestrator app whose actions.dryRun is the string \"false\"" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.actions.dryRun) = \"false\"" "${LOCAL_APPS}" |
        cluster orchestrator-actions-dry-run-string)"
# The daily review, issue #483: on in the kind cluster's server only, with its repo, New Relic account, region and
# cluster, and its New Relic key from an environment variable
[[ "$(yq "${ORCHESTRATOR} | .releases[0].values.config.dailyReview.enabled" "${LOCAL_APPS}")" == "true" ]] ||
    { echo "FAIL: the kind cluster's claude-orchestrator hasn't config.dailyReview.enabled true" >&2; failures=$((failures + 1)); }
[[ "$(yq "${ORCHESTRATOR} | .releases[0].values.config.dailyReview.enabled // false" "${TARGET_APPS}")" == "false" ]] ||
    { echo "FAIL: the EKS cluster's claude-orchestrator has config.dailyReview on" >&2; failures=$((failures + 1)); }
REVIEW="${ORCHESTRATOR} | .releases[0].values"
expect pass "a claude-orchestrator app with the daily review off" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${REVIEW}.config.dailyReview.enabled) = false | (${REVIEW}.config.dailyReview) |= del(.repo)" \
        "${LOCAL_APPS}" | cluster orchestrator-review-off)"
expect pass "a claude-orchestrator app with the daily review and no New Relic sweep" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${REVIEW}) |= del(.newRelicApiKeySecret) | (${REVIEW}.config.dailyReview) |= del(.newRelic)" \
        "${LOCAL_APPS}" | cluster orchestrator-review-no-sweep)"
expect fail "a claude-orchestrator app with the daily review on a cluster that isn't kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${REVIEW}.config.dailyReview) = {\"enabled\": true, \"repo\": \"pc-dae-gitops/mac-k8s\"}" "${TARGET_APPS}" |
        cluster orchestrator-review-eks "" false)"
expect fail "a claude-orchestrator app whose dailyReview.enabled is the string \"true\"" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${REVIEW}.config.dailyReview.enabled) = \"true\"" "${LOCAL_APPS}" |
        cluster orchestrator-review-string)"
expect fail "a claude-orchestrator app with the daily review and no repo" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${REVIEW}.config.dailyReview) |= del(.repo)" "${LOCAL_APPS}" | cluster orchestrator-review-no-repo)"
expect fail "a claude-orchestrator app whose daily review repo isn't one of its repositories" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${REVIEW}.config.dailyReview.repo) = \"example/other\"" "${LOCAL_APPS}" |
        cluster orchestrator-review-other-repo)"
expect fail "a claude-orchestrator app whose New Relic key is in the file" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | .secrets[\"claude-newrelic-api-key\"].NEW_RELIC_API_KEY) = \"NRAK-EXAMPLE\"" \
        "${LOCAL_APPS}" | cluster orchestrator-review-literal-key)"
expect fail "a claude-orchestrator app whose newRelicApiKeySecret isn't one of its secrets" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR}) |= del(.secrets[\"claude-newrelic-api-key\"])" "${LOCAL_APPS}" |
        cluster orchestrator-review-no-secret)"
expect fail "a claude-orchestrator app whose daily review has a New Relic account but no newRelicApiKeySecret" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${REVIEW}) |= del(.newRelicApiKeySecret)" "${LOCAL_APPS}" | cluster orchestrator-review-no-key)"
expect fail "a claude-orchestrator app whose daily review New Relic account isn't an ID" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${REVIEW}.config.dailyReview.newRelic.accountId) = \"abc\"" "${LOCAL_APPS}" |
        cluster orchestrator-review-bad-account)"
expect fail "a claude-orchestrator app whose daily review New Relic account is a deploy-apps.sh variable" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${REVIEW}.config.dailyReview.newRelic.accountId) = \"\${NEWRELIC_ACCOUNT_ID}\"" "${LOCAL_APPS}" |
        cluster orchestrator-review-account-variable)"
expect fail "a claude-orchestrator app whose daily review New Relic region isn't US or EU" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${REVIEW}.config.dailyReview.newRelic.region) = \"AP\"" "${LOCAL_APPS}" |
        cluster orchestrator-review-bad-region)"
expect fail "a claude-orchestrator app whose daily review has no New Relic cluster" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${REVIEW}.config.dailyReview.newRelic) |= del(.cluster)" "${LOCAL_APPS}" |
        cluster orchestrator-review-no-cluster)"
expect fail "a claude-orchestrator app with actions on and admissionPolicy off" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | .releases[0].values.admissionPolicy.enabled) = false" "${LOCAL_APPS}" |
        cluster orchestrator-actions-no-policy)"
expect pass "a claude-orchestrator app with actions off and admissionPolicy off" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | .releases[0].values) |= (.admissionPolicy.enabled = false |
        .config.actions.enabled = false)" "${LOCAL_APPS}" | cluster orchestrator-actions-off-no-policy)"
expect pass "a claude-orchestrator app whose deniedNamespaces add one" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.actions.deniedNamespaces) = [\"kube-system\",
        \"flux-system\", \"vault\", \"external-secrets\", \"kyverno\", \"consul\"]" "${LOCAL_APPS}" |
        cluster orchestrator-actions-denied)"
expect fail "a claude-orchestrator app whose deniedNamespaces leave out flux-system" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.actions.deniedNamespaces) = [\"kube-system\",
        \"vault\", \"external-secrets\", \"kyverno\"]" "${LOCAL_APPS}" | cluster orchestrator-actions-no-flux)"
expect fail "two claude-orchestrator apps" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "${ONLY_ORCHESTRATOR} | .spec.defaultValues.apps += .spec.defaultValues.apps" "${LOCAL_APPS}" |
        cluster orchestrator-two)"
expect fail "a claude-orchestrator app with a GitHub App ID that isn't an environment variable" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | .secrets.claude-orchestrator-github-app.github_app_id) = \"12345\"" "${LOCAL_APPS}" |
        cluster orchestrator-literal-id)"
expect fail "a claude-orchestrator repository in a namespace that isn't a Claude agent runner set's" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.repositories) += [{\"repo\": \"pc-dae-voters/voters\",
        \"namespace\": \"voters\"}]" "${LOCAL_APPS}" | cluster orchestrator-other-namespace)"
# selfPaths, after whose merge the server checks its own rollout, issue #550: non-empty relative paths, and on the kind
# cluster mac-k8s's lists images/claude-orchestrator/
MAC_K8S_REPO='.releases[0].values.config.repositories[] | select(.repo == "pc-dae-gitops/mac-k8s")'
[[ "$(yq -r "${ORCHESTRATOR} | ${MAC_K8S_REPO} | .selfPaths | contains([\"images/claude-orchestrator/\"])" \
    "${LOCAL_APPS}")" == "true" ]] ||
    { echo "FAIL: the kind cluster's claude-orchestrator doesn't list mac-k8s's images/claude-orchestrator/ in selfPaths" >&2
        failures=$((failures + 1)); }
expect fail "a claude-orchestrator repository with an empty selfPaths entry" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | ${MAC_K8S_REPO} | .selfPaths) += [\"\"]" "${LOCAL_APPS}" |
        cluster orchestrator-self-empty)"
expect fail "a claude-orchestrator repository with an absolute selfPaths entry" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | ${MAC_K8S_REPO} | .selfPaths) += [\"/images/\"]" "${LOCAL_APPS}" |
        cluster orchestrator-self-absolute)"
expect fail "a claude-orchestrator repository with a ./ selfPaths entry" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | ${MAC_K8S_REPO} | .selfPaths) += [\"./images/\"]" "${LOCAL_APPS}" |
        cluster orchestrator-self-dot)"
expect fail "a claude-orchestrator repository whose selfPaths is a string" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | ${MAC_K8S_REPO} | .selfPaths) = \"images/claude-orchestrator/\"" \
        "${LOCAL_APPS}" | cluster orchestrator-self-string)"
expect fail "a claude-orchestrator repository with an empty selfPaths list" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.repositories[] |
        select(.repo == \"pc-dae-gitops/aws-eks-voters\") | .selfPaths) = []" "${LOCAL_APPS}" |
        cluster orchestrator-self-empty-list)"
expect fail "a kind cluster's claude-orchestrator whose mac-k8s selfPaths leave out images/claude-orchestrator/" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | ${MAC_K8S_REPO} | .selfPaths) = [\"local-cluster/apps/claude-orchestrator/\"]" \
        "${LOCAL_APPS}" | cluster orchestrator-self-no-image)"
expect fail "a kind cluster's claude-orchestrator whose mac-k8s entry has no selfPaths" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(yq "(${ORCHESTRATOR} | ${MAC_K8S_REPO}) |= del(.selfPaths)" "${LOCAL_APPS}" |
        cluster orchestrator-self-none)"
expect pass "a claude-orchestrator repository without selfPaths, other than mac-k8s on kind" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.repositories[] |
        select(.repo == \"pc-dae-gitops/aws-eks-voters\")) |= del(.selfPaths)" "${LOCAL_APPS}" |
        cluster orchestrator-self-optional)"
expect fail "a Claude agent runner set without sessionStore on a cluster with claude-orchestrator" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${VOTERS_RUNNER}) |= del(.sessionStore)" "${LOCAL_APPS}" | cluster session-store-off)"
expect fail "a Claude agent runner set with another sessionStore.url" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${VOTERS_RUNNER} | .sessionStore.url) = \"http://claude-orchestrator.other.svc:8080\"" "${LOCAL_APPS}" |
        cluster session-store-url)"
expect fail "a Claude agent runner set whose namespace isn't in claude-orchestrator's repositories" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq "(${ORCHESTRATOR} | .releases[0].values.config.repositories) |=
        map(select(.namespace != \"claude-pc-dae-voters-voters\"))" "${LOCAL_APPS}" | cluster session-store-missing)"
expect fail "a Claude agent runner set with sessionStore on a cluster without claude-orchestrator" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(yq '.spec.defaultValues.apps |= map(select(.name != "claude-orchestrator"))' "${LOCAL_APPS}" |
        cluster session-store-no-orchestrator)"

# A tempo release's GOMEMLIMIT, goMemLimitPercentage, the chart's 85% by default, must be at least 5 points below
# KubeContainerMemoryHigh's 70%, as Mimir's, issue #321
expect pass "a tempo release with GOMEMLIMIT 5 below the alert's threshold" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(obs_app tempo ./tempo/tempo '              goMemLimitPercentage: 65' | cluster tempo-gomem-65)"
expect pass "a tempo release without GOMEMLIMIT" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(obs_app tempo ./tempo/tempo '              goMemLimitPercentage: 0' | cluster tempo-no-gomem)"
expect fail "a tempo release with the chart's default GOMEMLIMIT" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(obs_app tempo ./tempo/tempo | cluster tempo-default-gomem)"
if ! grep -q "tempo, release tempo's goMemLimitPercentage 85 is above 65" "${work}/output"; then
    echo "FAIL: a tempo release with the chart's default GOMEMLIMIT: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "a tempo release with a GOMEMLIMIT percentage that isn't a number" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(obs_app tempo ./tempo/tempo '              goMemLimitPercentage: "60%"' | cluster tempo-gomem-string)"

# A voters app's votersTracing is the string "true" or "false", and with "true" the otel gateway sends traces to a
# tempo app's Tempo and Grafana has its data source, issue #321
# tracing_apps <votersTracing YAML> [<gateway targets.tempo YAML>] [<grafana datasources.tempo YAML>] [<tempo app's
# namespace, none for no tempo app>] [<more voters config YAML>]: a voters app, and the otel, tempo and grafana apps
function tracing_apps() {
    local gateway="${2-                tempo:
                  enabled: true}" grafana="${3-                tempo:
                  enabled: true}" tempo="${4-tempo}"
    [[ -n "${gateway}" ]] || gateway='                {}'
    [[ -n "${grafana}" ]] || grafana='                {}'
    cat <<APPS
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
          votersRegistry: docker.io/paulcarltondae
          votersImageTag: "1.2.0"
$1
${5:-}
      - name: otel
        namespace: otel
        source:
          sourceGitServer: github.com
          sourceGitHubOrg: pc-dae
          sourceGitHubRepo: observability
        releases:
          - name: otel-gateway
            chart: ./otel/gateway/collector
            values:
              targets:
${gateway}
      - name: grafana
        namespace: grafana
        source:
          sourceGitServer: github.com
          sourceGitHubOrg: pc-dae
          sourceGitHubRepo: observability
        releases:
          - name: grafana
            chart: ./grafana/grafana
            values:
              alerting:
                github:
                  enabled: true
                rules:
                  enabled: true
              grafana:
                persistence:
                  enabled: true
              datasources:
${grafana}
APPS
    if [[ -n "${tempo}" ]]; then
        cat <<APPS
      - name: tempo
        namespace: ${tempo}
        source:
          sourceGitServer: github.com
          sourceGitHubOrg: pc-dae
          sourceGitHubRepo: observability
        releases:
          - name: tempo
            chart: ./tempo/tempo
            values:
              goMemLimitPercentage: 60
APPS
    fi
}
expect pass "a traced voters app with the otel gateway's tempo target, a tempo app and Grafana's data source" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(tracing_apps '          votersTracing: "true"' | cluster tracing)"
expect pass "a voters app with votersTracing \"false\" and no tempo app" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(tracing_apps '          votersTracing: "false"' "" "" "" | cluster tracing-off)"
expect fail "a voters app with votersTracing true, a boolean" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(tracing_apps '          votersTracing: true' | cluster tracing-boolean)"
if ! grep -q "voters's config.votersTracing true isn't the string \"true\" or \"false\"" "${work}/output"; then
    echo "FAIL: a voters app with votersTracing true, a boolean: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "a traced voters app with no tempo app" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(tracing_apps '          votersTracing: "true"' "" "" "" | cluster tracing-no-tempo)"
if ! grep -q "but no app has a tempo chart release" "${work}/output" ||
    ! grep -q "otel, release otel-gateway doesn't set targets.tempo.enabled: true" "${work}/output" ||
    ! grep -q "grafana, release grafana doesn't set datasources.tempo.enabled: true" "${work}/output"; then
    echo "FAIL: a traced voters app with no tempo app: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect fail "a traced voters app with the gateway's tempo target off" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(tracing_apps '          votersTracing: "true"' '                tempo:
                  enabled: false' | cluster tracing-gateway-off)"
expect fail "a traced voters app without Grafana's Tempo data source" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(tracing_apps '          votersTracing: "true"' '                tempo:
                  enabled: true' "" | cluster tracing-no-datasource)"
expect fail "a traced voters app with its tempo app in another namespace than the defaults'" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(tracing_apps '          votersTracing: "true"' '                tempo:
                  enabled: true' '                tempo:
                  enabled: true' traces | cluster tracing-tempo-namespace)"
if ! grep -q "targets.tempo.endpoint http://tempo.tempo.svc:4318 isn't in a tempo app's namespace" "${work}/output"; then
    echo "FAIL: a traced voters app with its tempo app in another namespace: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
expect pass "the same with the gateway's endpoint and Grafana's URL in that namespace" "${ROOT_DIR}/bin/ci-apps.sh" \
    --policy-only "$(tracing_apps '          votersTracing: "true"' '                tempo:
                  enabled: true
                  endpoint: http://tempo.traces.svc:4318' '                tempo:
                  enabled: true
                  url: http://tempo.traces.svc:3200' traces | cluster tracing-tempo-traces)"
expect fail "a traced voters app whose votersOtelEndpoint isn't the otel gateway's namespace" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(tracing_apps '          votersTracing: "true"' '                tempo:
                  enabled: true' '                tempo:
                  enabled: true' tempo '          votersOtelEndpoint: http://collector.observability.svc:4318' |
        cluster tracing-endpoint)"

# An app's deploy.preScript and deploy.postScript, which mac-k8s's deploy-apps.sh runs with Vault's root token,
# pc-dae-gitops/mac-k8s#207: a tracked, executable bin/apps/*.sh that passes shellcheck passes, and a deploy that isn't a
# map, another key, a value that isn't a string, an absolute, .. or whitespace path, one outside bin/apps/, a missing,
# untracked or non-executable script, a symbolic link, one that fails shellcheck, an apps.yaml outside a git
# repository, or a mac-k8s whose deploy-apps.sh doesn't run them, fail
hooks_repo="${work}/hooks-repo"
mkdir -p "${hooks_repo}/bin/apps"
git -C "${hooks_repo}" init -q
# shellcheck disable=SC2016 # the sample scripts' variables expand when they run, not here
printf '#!/usr/bin/env bash\nset -euo pipefail\necho "post-deploy for ${appName:?}"\n' > "${hooks_repo}/bin/apps/post.sh"
# shellcheck disable=SC2016 # an unquoted variable, which shellcheck reports in the sample script
printf '#!/usr/bin/env bash\necho $UNQUOTED_VAR\n' > "${hooks_repo}/bin/apps/bad.sh"
printf '#!/usr/bin/env bash\necho untracked\n' > "${hooks_repo}/bin/apps/untracked.sh"
printf '#!/usr/bin/env bash\necho plain\n' > "${hooks_repo}/bin/apps/plain.sh"
printf '#!/usr/bin/env bash\necho elsewhere\n' > "${hooks_repo}/bin/elsewhere.sh"
chmod +x "${hooks_repo}/bin/apps/post.sh" "${hooks_repo}/bin/apps/bad.sh" "${hooks_repo}/bin/apps/untracked.sh" \
    "${hooks_repo}/bin/elsewhere.sh"
ln -s post.sh "${hooks_repo}/bin/apps/link.sh"
git -C "${hooks_repo}" add bin/apps/post.sh bin/apps/bad.sh bin/apps/plain.sh bin/apps/link.sh bin/elsewhere.sh
# hooks <cluster> <deploy YAML>: the example app with that deploy, in a cluster folder in hooks_repo, prints its path
function hooks() {
    app example "" | DEPLOY="$2" yq '.spec.defaultValues.apps[0].deploy = (strenv(DEPLOY) | from_yaml)' |
        cluster "hooks-repo/$1"
}
expect pass "an app with tracked, executable pre and post deploy scripts" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only \
    "$(hooks hooks-pass '{preScript: bin/apps/post.sh, postScript: bin/apps/post.sh}')"
mkdir -p "${work}/mac-k8s-hooks/bin"
echo 'preScript postScript' > "${work}/mac-k8s-hooks/bin/deploy-apps.sh"
expect pass "deploy scripts with a mac-k8s that runs them" env MAC_K8S_DIR="${work}/mac-k8s-hooks" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(hooks hooks-mac-k8s-new '{postScript: bin/apps/post.sh}')"
expect fail "deploy scripts with a mac-k8s that doesn't run them" env MAC_K8S_DIR="${work}/mac-k8s-old" \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(hooks hooks-mac-k8s-old '{postScript: bin/apps/post.sh}')"
if ! grep -q "doesn't run them, see pc-dae-gitops/mac-k8s#207" "${work}/output"; then
    echo "FAIL: deploy scripts with a mac-k8s that doesn't run them: not reported" >&2
    sed 's/^/    /' "${work}/output" >&2
    failures=$((failures + 1))
fi
n=0
while IFS='|' read -r description deploy; do
    n=$((n + 1))
    expect fail "${description}" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "$(hooks "hooks-fail-${n}" "${deploy}")"
done <<'CASES'
a deploy that isn't a map|bin/apps/post.sh
a deploy with another key|{preScript: bin/apps/post.sh, runScript: bin/apps/post.sh}
a deploy script that isn't a string|{postScript: [bin/apps/post.sh]}
an empty deploy script|{postScript: ""}
an absolute deploy script path|{postScript: /bin/apps/post.sh}
a deploy script path with ..|{postScript: bin/apps/../apps/post.sh}
a deploy script path with whitespace|{postScript: "bin/apps/post .sh"}
a deploy script outside bin/apps|{postScript: bin/elsewhere.sh}
a deploy script in a folder under bin/apps|{postScript: bin/apps/sub/post.sh}
a missing deploy script|{postScript: bin/apps/missing.sh}
a deploy script that is a symbolic link|{postScript: bin/apps/link.sh}
an untracked deploy script|{postScript: bin/apps/untracked.sh}
a deploy script that isn't executable|{postScript: bin/apps/plain.sh}
a deploy script that fails shellcheck|{postScript: bin/apps/bad.sh}
CASES
app example "" | yq '.spec.defaultValues.apps[0].deploy.postScript = "bin/apps/post.sh"' > "${work}/hooks-no-git.yaml"
expect fail "deploy scripts in an apps.yaml outside a git repository" env -u CI_APPS_REPO \
    "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "${work}/hooks-no-git.yaml"
expect pass "deploy scripts in an apps.yaml copied from the repository, with CI_APPS_REPO" \
    env CI_APPS_REPO="${hooks_repo}" "${ROOT_DIR}/bin/ci-apps.sh" --policy-only "${work}/hooks-no-git.yaml"

# bin/ci-runner-scale-sets.sh: the repository's scale set names are unique and every kind one has an aws- one, the
# same name in two clusters, a kind scale set without an aws- one, or a runner set without a name, fail
expect pass "the repository's runner scale set names" "${ROOT_DIR}/bin/ci-runner-scale-sets.sh"
sed 's/runnerScaleSetName: aws-claude-pc-dae-voters-voters$/runnerScaleSetName: claude-pc-dae-voters-voters/' \
    "${ROOT_DIR}/target-cluster/apps/inputs/apps.yaml" > "${work}/duplicate-scale-set.yaml"
expect fail "a runner scale set name in two clusters" "${ROOT_DIR}/bin/ci-runner-scale-sets.sh" \
    "${ROOT_DIR}/local-cluster/apps/inputs/apps.yaml" "${work}/duplicate-scale-set.yaml"
# A kind scale set without its aws- one on the EKS cluster, e.g. the alerts workflow's
# aws-pc-dae-gitops-aws-eks-voters-runners, fails
sed 's/runnerScaleSetName: aws-pc-dae-gitops-aws-eks-voters-runners$/runnerScaleSetName: aws-example-runners/' \
    "${ROOT_DIR}/target-cluster/apps/inputs/apps.yaml" > "${work}/missing-prefixed-scale-set.yaml"
expect fail "a kind runner scale set with no aws- one" "${ROOT_DIR}/bin/ci-runner-scale-sets.sh" --prefix aws \
    "${ROOT_DIR}/local-cluster/apps/inputs/apps.yaml" "${work}/missing-prefixed-scale-set.yaml"
expect pass "the same without --prefix" "${ROOT_DIR}/bin/ci-runner-scale-sets.sh" \
    "${ROOT_DIR}/local-cluster/apps/inputs/apps.yaml" "${work}/missing-prefixed-scale-set.yaml"
expect fail "a runner set without runnerScaleSetName" "${ROOT_DIR}/bin/ci-runner-scale-sets.sh" \
    "$(app claude-example "" | sed '/runnerScaleSetName:/d' | cluster no-scale-set-name)"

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
echo "bin/ci-apps.sh, bin/ci-apps-restored.sh, bin/ci-runner-scale-sets.sh and bin/ci-yaml.sh tests passed"
