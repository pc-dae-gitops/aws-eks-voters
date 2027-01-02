#!/usr/bin/env bash

# Tests bin/ci-kind-config.sh offline, against a sample mac-k8s with the host-data and metrics extras: it passes with
# this repository's resources/kind.yaml and fails when the configuration has more than one node, sets no
# systemReserved memory, sets only some of evictionHard's thresholds, uses a variable kind-cluster.sh doesn't set, or
# when host-data is an extra and the node doesn't mount /var/local-host-data, and when .envrc names an extra that
# doesn't exist, and when etcd's warning thresholds are missing or too low, or a ClusterConfiguration patch's extraArgs
# is a list, which kind would replace rather than merge.
# Needs yq and envsubst, which bin/ci-tools.sh installs.
# Usage: bin/ci-kind-config-test.sh
# Version: 1.1

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# The sample mac-k8s, its host-data and metrics extras, as mac-k8s's
mkdir -p "${work}/mac-k8s/resources/kind-extras"
cat > "${work}/mac-k8s/resources/kind-extras/host-data.yaml" <<'YAML'
allNodes:
  extraMounts:
  - hostPath: ${KIND_HOST_DATA_DIR}
    containerPath: /var/local-host-data
    readOnly: true
YAML
cat > "${work}/mac-k8s/resources/kind-extras/metrics.yaml" <<'YAML'
cluster:
  kubeadmConfigPatches:
  - |
    kind: ClusterConfiguration
    etcd:
      local:
        extraArgs:
          listen-metrics-urls: http://0.0.0.0:2381
  - |
    kind: KubeletConfiguration
    serverTLSBootstrap: true
YAML
export MAC_K8S_DIR="${work}/mac-k8s"

# envrc <name> <extras>: an .envrc with KIND_EXTRAS' default
function envrc() {
    echo "export KIND_EXTRAS=\"\${KIND_EXTRAS-$2}\"" > "${work}/$1.envrc"
}
envrc good "metrics host-data"
envrc missing "metrics no-such-extra"

failures=0
# expect <pass|fail> <description> <kind.yaml> <.envrc> [<message the failure must print>]
function expect() {
    local outcome="$1" description="$2" config="$3" env="$4" message="${5:-}"
    if "${ROOT_DIR}/bin/ci-kind-config.sh" "${config}" "${env}" > "${work}/out" 2>&1; then
        result=pass
    else
        result=fail
    fi
    if [[ "${result}" != "${outcome}" ]] || { [[ -n "${message}" ]] && ! grep -qF -- "${message}" "${work}/out"; }; then
        echo "FAIL: ${description}: expected ${outcome}${message:+ with \"${message}\"}, got ${result}:" >&2
        sed 's/^/    /' "${work}/out" >&2
        failures=$((failures + 1))
    else
        echo "ok: ${description}"
    fi
}

# variant <name> <yq expression>: this repository's kind.yaml, changed by the expression
function variant() {
    yq "$2" "${ROOT_DIR}/resources/kind.yaml" > "${work}/$1.yaml"
}

expect pass "this repository's resources/kind.yaml" "${ROOT_DIR}/resources/kind.yaml" "${work}/good.envrc"
variant workers '.nodes += [{"role": "worker"}, {"role": "worker"}]'
expect fail "a control plane and two workers" "${work}/workers.yaml" "${work}/good.envrc" "has 3 nodes, not 1"
variant unreserved '.kubeadmConfigPatches = []'
expect fail "no KubeletConfiguration patch" "${work}/unreserved.yaml" "${work}/good.envrc" \
    "no KubeletConfiguration patch sets systemReserved.memory"
variant partial '.kubeadmConfigPatches[0] = "kind: KubeletConfiguration\nsystemReserved:\n  memory: 2Gi\nevictionHard:\n  memory.available: 500Mi\n"'
expect fail "evictionHard without kind's disk thresholds" "${work}/partial.yaml" "${work}/good.envrc" \
    "evictionHard's nodefs.available"
# shellcheck disable=SC2016 # the variable is for envsubst
variant unset '.nodes[0].image = "${KIND_NO_SUCH_VARIABLE}"'
# shellcheck disable=SC2016 # the message names the variable
expect fail "a variable kind-cluster.sh doesn't set" "${work}/unset.yaml" "${work}/good.envrc" \
    'variable ${KIND_NO_SUCH_VARIABLE} not set'
variant unlabelled 'del(.nodes[0].labels)'
expect fail "a node that isn't ingress-ready" "${work}/unlabelled.yaml" "${work}/good.envrc" "labelled ingress-ready"
variant etcd_default 'del(.kubeadmConfigPatches[] | select(test("kind: ClusterConfiguration")))'
expect fail "etcd's default warning thresholds" "${work}/etcd_default.yaml" "${work}/good.envrc" \
    "no ClusterConfiguration patch sets etcd's warning-apply-duration"
variant etcd_low '(.kubeadmConfigPatches[] | select(test("kind: ClusterConfiguration"))) |= sub("warning-unary-request-duration: 1s", "warning-unary-request-duration: 300ms")'
expect fail "etcd's request warning below 1s" "${work}/etcd_low.yaml" "${work}/good.envrc" \
    "etcd's warning-unary-request-duration is 300ms, below 1000ms"
variant etcd_list '.kubeadmConfigPatches += ["kind: ClusterConfiguration\netcd:\n  local:\n    extraArgs:\n    - name: warning-apply-duration\n      value: 500ms\n"]'
expect fail "a ClusterConfiguration patch with extraArgs' list form" "${work}/etcd_list.yaml" "${work}/good.envrc" \
    "has an extraArgs that isn't a map"
expect fail "an extra that doesn't exist" "${ROOT_DIR}/resources/kind.yaml" "${work}/missing.envrc" \
    "kind extra no-such-extra"
# host-data's mount is in its extra, so without the extra's file there's no mount
rm "${work}/mac-k8s/resources/kind-extras/host-data.yaml"
touch "${work}/mac-k8s/resources/kind-extras/host-data.sh"
expect fail "host-data with no /var/local-host-data mount" "${ROOT_DIR}/resources/kind.yaml" "${work}/good.envrc" \
    "doesn't mount /var/local-host-data"

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} bin/ci-kind-config.sh test(s) failed" >&2
    exit 1
fi
echo "bin/ci-kind-config.sh tests passed"
