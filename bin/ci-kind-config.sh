#!/usr/bin/env bash

# Checks the kind cluster's configuration, resources/kind.yaml, which setup.sh --kind uses instead of mac-k8s's default:
# renders it as pc-dae-gitops/mac-k8s's bin/kind-cluster.sh does, with envsubst, then merges the extras .envrc's
# KIND_EXTRAS default lists, mac-k8s's resources/kind-extras/<extra>.yaml, or this repository's, with the same yq
# expressions, and checks the result:
#  - it only uses the variables kind-cluster.sh and the extras set, envsubst leaves no other ${...} empty
#  - it has one node, a control-plane, labelled ingress-ready, which maps the ingress ports 80 and 443 to the host and
#    mounts ${KIND_DATA_DIR}/storage at /var/local-path-provisioner, and /var/local-host-data when host-data is an
#    extra: kind's nodes all report the whole Docker VM's memory, so more nodes let the scheduler start pods for more
#    memory than there is, see the Memory section of README.md
#  - its KubeletConfiguration patches, the extras' too, parse, set systemReserved.memory, and set evictionHard's
#    memory.available and kind's nodefs.available, nodefs.inodesFree and imagefs.available: setting evictionHard
#    replaces kind's, and a threshold left out is 0, so the kubelet wouldn't evict pods when the VM's memory runs out
# Needs yq, git and envsubst, which bin/ci-tools.sh installs. Clones mac-k8s at MAC_K8S_REF, default main, unless
# MAC_K8S_DIR is set to a clone.
# Usage: bin/ci-kind-config.sh [<kind.yaml> [<.envrc>]]
#   Default: resources/kind.yaml and .envrc. Prints the rendered configuration with CI_KIND_CONFIG_PRINT=true.
# Version: 1.0

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
kind_config="${1:-${ROOT_DIR}/resources/kind.yaml}"
envrc="${2:-${ROOT_DIR}/.envrc}"

if [[ ! -f "${kind_config}" ]]; then
    echo "no ${kind_config}, setup.sh --kind uses mac-k8s's default kind configuration"
    exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

mac_k8s="${MAC_K8S_DIR:-}"
if [[ -z "${mac_k8s}" ]]; then
    mac_k8s="${work}/mac-k8s"
    git clone --quiet --depth 1 --branch "${MAC_K8S_REF:-main}" https://github.com/pc-dae-gitops/mac-k8s.git \
        "${mac_k8s}"
fi

# .envrc's KIND_EXTRAS default, export KIND_EXTRAS="${KIND_EXTRAS-<extras>}"
# shellcheck disable=SC2016 # a literal ${, not a variable
extras="$(sed -n 's/^export KIND_EXTRAS="\${KIND_EXTRAS-\(.*\)}"$/\1/p' "${envrc}")"
if [[ -z "${extras}" ]]; then
    echo "FAIL: ${envrc} has no export KIND_EXTRAS=\"\${KIND_EXTRAS-<extras>}\" line" >&2
    exit 1
fi

# The variables kind-cluster.sh and the extras' scripts set, sample values
export KIND_CLUSTER_NAME=local KIND_HTTP_PORT=80 KIND_HTTPS_PORT=443 KIND_LISTEN_ADDRESS=127.0.0.1
export KIND_DATA_DIR=/kind-data KIND_CERTS_DIR=/kind-data/certs.d KIND_CA_CERT=/ca/CA.cer KIND_CA_KEY=/ca/CA.key
export KIND_REGISTRY_PORT=5001 KIND_IMAGE_GC_MAX_AGE=168h KIND_HOST_DATA_DIR=/host-data
export KIND_AUDIT_POLICY=/audit-policy.yaml

rendered="${work}/kind.yaml"
if ! envsubst -no-unset < "${kind_config}" > /dev/null 2> "${work}/envsubst.log"; then
    echo "FAIL: ${kind_config} has a variable kind-cluster.sh doesn't set: $(cat "${work}/envsubst.log")" >&2
    exit 1
fi
envsubst < "${kind_config}" > "${rendered}"
for extra in ${extras}; do
    # This repository's resources/kind-extras/<extra>.yaml, else mac-k8s's, as kind-cluster.sh's local_or_global
    local_extras="${ROOT_DIR}/resources/kind-extras"
    extra_file="${local_extras}/${extra}.yaml"
    [[ -f "${extra_file}" ]] || extra_file="${mac_k8s}/resources/kind-extras/${extra}.yaml"
    if [[ ! -f "${extra_file}" ]]; then
        if [[ ! -f "${local_extras}/${extra}.sh" && ! -f "${mac_k8s}/resources/kind-extras/${extra}.sh" ]]; then
            echo "FAIL: kind extra ${extra}, in ${envrc}'s KIND_EXTRAS, isn't in resources/kind-extras" >&2
            exit 1
        fi
        continue
    fi
    export EXTRA_CONFIG="${work}/${extra}.yaml"
    envsubst < "${extra_file}" > "${EXTRA_CONFIG}"
    yq -i '. *+ (load(strenv(EXTRA_CONFIG)).cluster // {})' "${rendered}"
    yq -i '(.nodes[] | select(.role == "control-plane")) |= . *+ (load(strenv(EXTRA_CONFIG)).controlPlane // {})' \
        "${rendered}"
    yq -i '.nodes[] |= . *+ (load(strenv(EXTRA_CONFIG)).allNodes // {})' "${rendered}"
done
if [[ "${CI_KIND_CONFIG_PRINT:-false}" == "true" ]]; then
    cat "${rendered}"
fi

failures=0
function fail() {
    echo "FAIL: ${kind_config}: $*" >&2
    failures=$((failures + 1))
}

[[ "$(yq '.kind' "${rendered}")" == "Cluster" ]] || fail "kind isn't Cluster"
nodes="$(yq '.nodes | length' "${rendered}")"
[[ "${nodes}" == "1" ]] || fail "has ${nodes} nodes, not 1"
[[ "$(yq '.nodes[0].role' "${rendered}")" == "control-plane" ]] || fail "its node isn't a control-plane"
[[ "$(yq '.nodes[0].labels["ingress-ready"]' "${rendered}")" == "true" ]] ||
    fail "its node isn't labelled ingress-ready"
for port in 80 443; do
    [[ "$(yq ".nodes[0].extraPortMappings[] | select(.containerPort == ${port}) | .hostPort" "${rendered}")" != "" ]] ||
        fail "its node doesn't map port ${port} to the host"
done
mounts="$(yq '.nodes[0].extraMounts[].containerPath' "${rendered}")"
grep -qx /var/local-path-provisioner <<<"${mounts}" || fail "its node doesn't mount /var/local-path-provisioner"
if grep -qw host-data <<<"${extras}"; then
    grep -qx /var/local-host-data <<<"${mounts}" ||
        fail "host-data is an extra, but its node doesn't mount /var/local-host-data"
fi

# The KubeletConfiguration patches, merged in order, as kubeadm applies them
kubelet="${work}/kubelet.yaml"
echo '{}' > "${kubelet}"
count="$(yq '.kubeadmConfigPatches | length' "${rendered}")"
for ((i = 0; i < count; i++)); do
    yq ".kubeadmConfigPatches[${i}]" "${rendered}" > "${work}/patch.yaml"
    if ! yq '.' "${work}/patch.yaml" > /dev/null 2>&1; then
        fail "kubeadmConfigPatches[${i}] isn't YAML"
        continue
    fi
    if [[ "$(yq '.kind' "${work}/patch.yaml")" == "KubeletConfiguration" ]]; then
        export PATCH="${work}/patch.yaml"
        yq -i '. * load(strenv(PATCH))' "${kubelet}"
    fi
done
[[ "$(yq '.systemReserved.memory // ""' "${kubelet}")" != "" ]] ||
    fail "no KubeletConfiguration patch sets systemReserved.memory"
for threshold in memory.available nodefs.available nodefs.inodesFree imagefs.available; do
    [[ "$(yq ".evictionHard[\"${threshold}\"] // \"\"" "${kubelet}")" != "" ]] ||
        fail "no KubeletConfiguration patch sets evictionHard's ${threshold}, setting evictionHard replaces kind's"
done

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} kind configuration check(s) failed" >&2
    exit 1
fi
echo "kind configuration checks passed, extras: ${extras}, systemReserved memory" \
    "$(yq '.systemReserved.memory' "${kubelet}"), evictionHard memory.available" \
    "$(yq '.evictionHard["memory.available"]' "${kubelet}")"
