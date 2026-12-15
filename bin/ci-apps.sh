#!/usr/bin/env bash

# Checks the clusters' apps, <cluster>/apps/inputs/apps.yaml:
#  - Policy: only the CD runner scale sets, the cd-* apps, may have the write-scoped Docker Hub token, the
#    dockerhub-credentials secret, or set runner.buildkit.enabled, see the comments in local-cluster's apps.yaml.
#  - Every arc-runners chart release sets runnerImage: the chart's default image, paulcarltondae/arc-runner:<tag>, isn't
#    always published, and is prefixed with the cluster-config's registry.
#  - <cluster>/flux/cluster-config.yaml's registry is empty, i.e. Docker Hub, or a registry host, e.g. registry.example.com
#    or localhost:5001, not a Docker Hub account: the arc-runners chart puts it in front of paulcarltondae/arc-runner.
#  - Every arc-runners chart release, chart ./local-cluster/apps/arc-runners/chart: its values, with the ${...}
#    variables substituted as Flux does, from <cluster>/flux/cluster-config.yaml, the app's config and nameSpace, are
#    rendered with helm template against pc-dae-gitops/mac-k8s's chart, then the values the chart passes the upstream
#    gha-runner-scale-set chart are rendered with it, and everything, including the runner pod, is validated with
#    kubeconform against the Kubernetes and CRD schemas. A variable with no value and no default fails the check.
# Needs helm, yq, jq, python3 and git, installs kubeconform with bin/ci-tools.sh. Clones mac-k8s at MAC_K8S_REF, default
# main, unless MAC_K8S_DIR is set to a clone.
# Usage: bin/ci-apps.sh [--policy-only] [<apps.yaml>...]
#   Default: local-cluster/apps/inputs/apps.yaml and target-cluster/apps/inputs/apps.yaml. --policy-only skips the
#   rendering, it needs no network.
# Version: 1.1

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
ARC_RUNNERS_CHART="./local-cluster/apps/arc-runners/chart"
KUBERNETES_VERSION="${KUBERNETES_VERSION:-1.37.0}"
CRD_SCHEMAS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
MAC_K8S_REPO="${MAC_K8S_REPO:-https://github.com/pc-dae-gitops/mac-k8s.git}"
MAC_K8S_REF="${MAC_K8S_REF:-main}"

render=true
if [[ "${1:-}" == "--policy-only" ]]; then
    render=false
    shift
fi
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

function kubeconform_check() {
    kubeconform -strict -summary -kubernetes-version "${KUBERNETES_VERSION}" \
        -schema-location default -schema-location "${CRD_SCHEMAS}" "$@"
}

# substitute <variables JSON file> < values > substituted values: ${name} and ${name:=default}, as Flux's postBuild
# substitution does, failing on a variable with neither a value nor a default
function substitute() {
    python3 -I -c '
import json, re, sys
variables = json.load(open(sys.argv[1]))
missing = set()
def value(match):
    name, default = match.group(1), match.group(3)
    if name in variables and variables[name] is not None:
        return str(variables[name])
    if default is not None:
        return default
    missing.add(name)
    return match.group(0)
text = re.sub(r"\$\{([A-Za-z_][A-Za-z0-9_]*)(:=([^}]*))?\}", value, sys.stdin.read())
if missing:
    sys.exit("no value for variable(s): " + ", ".join(sorted(missing)))
sys.stdout.write(text)
' "$1"
}

# policy <apps.yaml>: the apps, other than cd-*, that have the Docker Hub credentials or BuildKit
function policy() {
    local apps="$1" offenders
    offenders="$(yq -r '
        .spec.defaultValues.apps // [] | .[] | select(.name | test("^cd-") | not) |
        select(
            ((.secrets // {}) | has("dockerhub-credentials")) or
            ([.releases // [] | .[] | .values.runner.envFromSecrets // [] | .[] | select(. == "dockerhub-credentials")] | length > 0) or
            ([.releases // [] | .[] | select(.values.runner.buildkit.enabled == true)] | length > 0)
        ) | .name' "${apps}")"
    local app
    while read -r app; do
        [[ -n "${app}" ]] || continue
        fail "${apps}: ${app} isn't a cd-* app but has the dockerhub-credentials secret or runner.buildkit.enabled"
    done <<<"${offenders}"

    # shellcheck disable=SC2016 # $app is a yq variable
    offenders="$(CHART="${ARC_RUNNERS_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select(.chart == strenv(CHART) and ((.values.runnerImage // "") == "")) |
        $app.name + ", release " + .name' "${apps}")"
    while read -r app; do
        [[ -n "${app}" ]] || continue
        fail "${apps}: ${app} doesn't set runnerImage, the arc-runners chart's default image isn't always published"
    done <<<"${offenders}"
}

# registry <cluster-config.yaml>: its registry is empty or a registry host, not a Docker Hub account
function registry() {
    local registry
    registry="$(yq -r '.data.registry // ""' "$1")"
    [[ -z "${registry}" || "${registry}" =~ ^(localhost|[^/]*[.:][^/]*)(/.*)?$ ]] ||
        fail "$1: registry \"${registry}\" isn't a registry host, leave it empty for Docker Hub"
}

function mac_k8s() {
    if [[ -n "${MAC_K8S_DIR:-}" ]]; then
        echo "${MAC_K8S_DIR}"
        return
    fi
    if [[ ! -d "${work}/mac-k8s" ]]; then
        git clone --quiet --depth 1 --branch "${MAC_K8S_REF}" "${MAC_K8S_REPO}" "${work}/mac-k8s"
    fi
    echo "${work}/mac-k8s"
}

# upstream_chart <registry> <chart> <version>: pulls the upstream chart once, prints its directory
function upstream_chart() {
    local dir="${work}/upstream/$2-$3"
    if [[ ! -d "${dir}" ]]; then
        helm pull "$1/$2" --version "$3" --untar --untardir "${dir}" >&2
    fi
    echo "${dir}/$2"
}

# release <apps.yaml> <app index> <release index> <cluster-config.yaml>
function release() {
    local apps="$1" app_index="$2" release_index="$3" cluster_config="$4"
    local app name namespace dir chart
    app="$(yq -r ".spec.defaultValues.apps[${app_index}].name" "${apps}")"
    namespace="$(yq -r ".spec.defaultValues.apps[${app_index}].namespace" "${apps}")"
    name="$(yq -r ".spec.defaultValues.apps[${app_index}].releases[${release_index}].name" "${apps}")"
    dir="${work}/${app}-${name}"
    mkdir -p "${dir}"
    echo "--- ${apps}: ${app}, release ${name}"

    # Flux's variables: the cluster's cluster-config, the app's config and its namespace
    yq -o json '.data // {}' "${cluster_config}" > "${dir}/cluster-config.json"
    yq -o json ".spec.defaultValues.apps[${app_index}].config // {}" "${apps}" > "${dir}/config.json"
    jq -s --arg namespace "${namespace}" '.[0] * .[1] * {"nameSpace": $namespace}' \
        "${dir}/cluster-config.json" "${dir}/config.json" > "${dir}/variables.json"
    yq ".spec.defaultValues.apps[${app_index}].releases[${release_index}].values // {}" "${apps}" > "${dir}/raw-values.yaml"
    if ! substitute "${dir}/variables.json" < "${dir}/raw-values.yaml" > "${dir}/values.yaml"; then
        fail "${apps}: ${app}, release ${name}: substituting its values"
        return
    fi

    chart="$(mac_k8s)/${ARC_RUNNERS_CHART#./}"
    if ! helm template "${name}" "${chart}" --namespace "${namespace}" -f "${dir}/values.yaml" > "${dir}/wrapper.yaml"; then
        fail "${apps}: ${app}, release ${name}: helm template of the arc-runners chart"
        return
    fi
    kubeconform_check "${dir}/wrapper.yaml" || fail "${apps}: ${app}, release ${name}: the arc-runners chart's resources"

    # The values the wrapper's HelmRelease passes the upstream chart, rendered as Flux would
    local registry upstream version upstream_dir
    registry="$(yq -r 'select(.kind == "OCIRepository") | .spec.url' "${dir}/wrapper.yaml")"
    version="$(yq -r 'select(.kind == "OCIRepository") | .spec.ref.tag' "${dir}/wrapper.yaml")"
    upstream="${registry##*/}"
    if ! upstream_dir="$(upstream_chart "${registry%/*}" "${upstream}" "${version}")"; then
        fail "${apps}: ${app}, release ${name}: pulling ${registry}:${version}"
        return
    fi
    yq 'select(.kind == "HelmRelease") | .spec.values' "${dir}/wrapper.yaml" > "${dir}/upstream-values.yaml"
    if ! helm template "${name}-upstream" "${upstream_dir}" --namespace "${namespace}" \
        --kube-version "${KUBERNETES_VERSION}" -f "${dir}/upstream-values.yaml" > "${dir}/upstream.yaml"; then
        fail "${apps}: ${app}, release ${name}: helm template of ${upstream}"
        return
    fi
    kubeconform_check "${dir}/upstream.yaml" || fail "${apps}: ${app}, release ${name}: ${upstream}'s resources"

    # The runner pod, as a Pod, so its spec is checked against the Kubernetes schema too
    yq 'select(.kind == "AutoscalingRunnerSet") | {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": "runner"}, "spec": .spec.template.spec}' \
        "${dir}/upstream.yaml" > "${dir}/pod.yaml"
    kubeconform_check "${dir}/pod.yaml" || fail "${apps}: ${app}, release ${name}: the runner pod"
}

if [[ "${render}" == "true" ]]; then
    "${ROOT_DIR}/bin/ci-tools.sh" kubeconform
    PATH="${HOME}/.local/bin:${PATH}"
fi

for apps in "${apps_files[@]}"; do
    if ! yq --exit-status '.kind == "ResourceSetInputProvider"' "${apps}" >/dev/null; then
        fail "${apps}: not a ResourceSetInputProvider"
        continue
    fi
    policy "${apps}"
    cluster_config="$(dirname "$(dirname "$(dirname "${apps}")")")/flux/cluster-config.yaml"
    if [[ -f "${cluster_config}" ]]; then
        registry "${cluster_config}"
    elif [[ "${render}" == "true" ]]; then
        fail "${apps}: no ${cluster_config} for its variables"
        continue
    fi
    [[ "${render}" == "true" ]] || continue

    app_count="$(yq '.spec.defaultValues.apps // [] | length' "${apps}")"
    for ((a = 0; a < app_count; a++)); do
        release_count="$(yq ".spec.defaultValues.apps[${a}].releases // [] | length" "${apps}")"
        for ((r = 0; r < release_count; r++)); do
            if [[ "$(yq -r ".spec.defaultValues.apps[${a}].releases[${r}].chart" "${apps}")" == "${ARC_RUNNERS_CHART}" ]]; then
                release "${apps}" "${a}" "${r}" "${cluster_config}"
            fi
        done
    done
done

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} check(s) failed" >&2
    exit 1
fi
echo "apps checks passed"
