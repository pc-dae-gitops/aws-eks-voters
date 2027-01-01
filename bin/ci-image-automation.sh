#!/usr/bin/env bash

# Checks Flux image automation, local-cluster/flux/image-automation.yaml, issue #409, and the pins it updates in the
# apps.yaml files:
#  - one ImageUpdateAutomation, Setters strategy, that checks out the cluster-config's GitHubBranch of a GitRepository
#    in the file for this repository, ${GitHubOrg}/${GitHubRepo}, and pushes to that branch, and whose policySelector
#    selects every ImagePolicy. The GitRepository authenticates as the automation's own GitHub App, provider github,
#    with the secret of an ExternalSecret in the file that reads github-image-automation from Vault, not another
#    App's, e.g. the alerts App's github-alerts, as the automation's App is in the default branch ruleset's bypass list
#  - every ImagePolicy uses an ImageRepository in the file, filterTags '^[0-9]+\.[0-9]+\.[0-9]+$', x.y.z releases only,
#    and a semver range '<major>.x', so a new major version, which may break the configuration, is a pull request of
#    its own
#  - every marker, {"$imagepolicy": "flux-system:<policy>[:tag]"}, names a policy in the file, and every policy has
#    one. A :tag marker's value is an x.y.z tag, a whole image marker's <ImageRepository image>:<x.y.z>, in the
#    policy's range, or the automation would move it to another major version
#  - every arc-runners release's runnerImage has the arc-runner marker, every claude-orchestrator release's imageTag
#    the claude-orchestrator:tag marker, and every pc-dae-voters/voters app's image tag, e.g. votersApiImageTag, the
#    marker of its image's own policy, e.g. voters-api:tag, issue #433. Its votersImageTag, the tag of an image without
#    its own setting, has no marker, as a release only pushes the images it changed, so one policy can't move them all
#  - every ImagePolicy is named after its ImageRepository's image, e.g. voters-api for docker.io/paulcarltondae/voters-api
#  - with Flux's own code, image-automation-controller at IAC_VERSION, the version the cluster runs: each policy picks
#    the latest x.y.z release in its range from sample tags, not a pre-release, and the setters change only the marked
#    lines, so the automation's commits don't reformat the files
#  - the automation file is valid, with kubeconform and the Flux CRDs' schemas
# --offline skips the last two, they need the network. Needs yq, jq, git and go, installs kubeconform with
# bin/ci-tools.sh.
# Usage: bin/ci-image-automation.sh [--offline] [--automation <image-automation.yaml>] [<apps.yaml>...]
#   Default: local-cluster/flux/image-automation.yaml, local-cluster/apps/inputs/apps.yaml and
#   target-cluster/apps/inputs/apps.yaml. The cluster-config.yaml next to the automation file gives the repository.
#   IAC_DIR, a clone of fluxcd/image-automation-controller at IAC_VERSION, saves cloning it.
# Version: 1.3

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
IAC_VERSION="${IAC_VERSION:-v1.2.5}"
TAG_PATTERN='^[0-9]+\.[0-9]+\.[0-9]+$'
# The voters apps' image tag settings, each the tag of the image of the same name, its policy, see the voters
# repository's deploy/kind/README.md
VOTERS_IMAGE_TAGS='{"votersApiImageTag": "voters-api", "votersDbImageTag": "voters-db",
    "votersLoaderImageTag": "voters-loader", "votersElectionManagerImageTag": "voters-election-manager",
    "votersSimEngineImageTag": "voters-sim-engine", "votersSimApiImageTag": "voters-sim-api",
    "votersMcpImageTag": "voters-mcp"}'

setters=true
automation="${ROOT_DIR}/local-cluster/flux/image-automation.yaml"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --offline) setters=false; shift ;;
        --automation) automation="$2"; shift 2 ;;
        *) break ;;
    esac
done
if [[ $# -gt 0 ]]; then
    apps_files=("$@")
else
    apps_files=("${ROOT_DIR}/local-cluster/apps/inputs/apps.yaml" "${ROOT_DIR}/target-cluster/apps/inputs/apps.yaml")
fi
cluster_config="$(dirname "${automation}")/cluster-config.yaml"

work="$(mktemp -d)"
trap '[[ -n "${KEEP_WORK:-}" ]] || rm -rf "${work}"' EXIT

failures=0
function fail() {
    echo "FAIL: $*" >&2
    failures=$((failures + 1))
}

yq -o=json ea '[.]' "${automation}" > "${work}/automation.json"
function objects() {
    jq -c --arg kind "$1" '.[] | select(.kind == $kind)' "${work}/automation.json"
}

# The ImageUpdateAutomation and its GitRepository
org="$(yq '.data.GitHubOrg' "${cluster_config}")"
repo="$(yq '.data.GitHubRepo' "${cluster_config}")"
branch="$(yq '.data.GitHubBranch' "${cluster_config}")"
mapfile -t automations < <(objects ImageUpdateAutomation)
if [[ ${#automations[@]} -ne 1 ]]; then
    fail "${automation} has ${#automations[@]} ImageUpdateAutomations, not one"
else
    iua="${automations[0]}"
    source_name="$(jq -r '.spec.sourceRef.name' <<<"${iua}")"
    url="$(jq -r --arg n "${source_name}" '.[] | select(.kind == "GitRepository" and .metadata.name == $n) |
        .spec.url' "${work}/automation.json")"
    if [[ "$(jq -r '.spec.sourceRef.kind' <<<"${iua}")" != "GitRepository" ]] ||
        ! [[ "${url%.git}" =~ ^https://github\.com/${org}/${repo}$ ]]; then
        fail "the ImageUpdateAutomation's sourceRef isn't a GitRepository in ${automation} for ${org}/${repo}"
    fi
    checkout="$(jq -r '.spec.git.checkout.ref.branch' <<<"${iua}")"
    push="$(jq -r '.spec.git.push.branch' <<<"${iua}")"
    [[ "${checkout}" == "${branch}" ]] ||
        fail "the ImageUpdateAutomation checks out ${checkout}, not the cluster's branch, ${branch}"
    [[ "${push}" == "${branch}" ]] ||
        fail "the ImageUpdateAutomation pushes to ${push}, not the branch it checks out, ${branch}, issue #409"
    secret="$(jq -r --arg n "${source_name}" '.[] | select(.kind == "GitRepository" and .metadata.name == $n) |
        if .spec.provider == "github" then .spec.secretRef.name else "" end' "${work}/automation.json")"
    if [[ -z "${secret}" ]] || ! jq -e --arg s "${secret}" 'any(.[]; .kind == "ExternalSecret" and
            .metadata.namespace == "flux-system" and .spec.target.name == $s and
            .spec.dataFrom == [{extract: {key: "github-image-automation"}}])' "${work}/automation.json" >/dev/null; then
        fail "the ImageUpdateAutomation's GitRepository doesn't use provider github with the secret of an ExternalSecret in ${automation} that reads github-image-automation from Vault, the automation's own GitHub App"
    fi
    [[ "$(jq -r '.spec.update.strategy' <<<"${iua}")" == "Setters" ]] ||
        fail "the ImageUpdateAutomation's update strategy isn't Setters"
    selector="$(jq -c '.spec.policySelector.matchLabels // {}' <<<"${iua}")"
    [[ "${selector}" != "{}" ]] || fail "the ImageUpdateAutomation has no policySelector.matchLabels"
fi

# The ImagePolicies, as {name, image, pattern, range}
jq -c '(map(select(.kind == "ImageRepository")) | map({(.metadata.name): .spec.image}) | add // {}) as $repos |
    .[] | select(.kind == "ImagePolicy") | {name: .metadata.name, namespace: .metadata.namespace,
    labels: (.metadata.labels // {}), image: $repos[.spec.imageRepositoryRef.name],
    pattern: .spec.filterTags.pattern, extract: .spec.filterTags.extract, range: .spec.policy.semver.range,
    policies: (.spec.policy | keys)}' "${work}/automation.json" > "${work}/policies.jsonl"
if [[ ! -s "${work}/policies.jsonl" ]]; then
    fail "${automation} has no ImagePolicies"
fi
while read -r policy; do
    name="$(jq -r '.name' <<<"${policy}")"
    [[ "$(jq -r '.namespace' <<<"${policy}")" == "flux-system" ]] || fail "ImagePolicy ${name} isn't in flux-system"
    image="$(jq -r '.image' <<<"${policy}")"
    if [[ "${image}" == "null" ]]; then
        fail "ImagePolicy ${name}'s ImageRepository isn't in ${automation}"
    elif [[ "${image##*/}" != "${name}" ]]; then
        fail "ImagePolicy ${name} isn't named after its ImageRepository's image, ${image}, so its markers name the image"
    fi
    [[ "$(jq -r '.pattern' <<<"${policy}")" == "${TAG_PATTERN}" ]] ||
        fail "ImagePolicy ${name}'s filterTags.pattern isn't '${TAG_PATTERN}', x.y.z releases only"
    [[ "$(jq -r '.extract' <<<"${policy}")" == "null" ]] || fail "ImagePolicy ${name}'s filterTags has an extract"
    [[ "$(jq -c '.policies' <<<"${policy}")" == '["semver"]' ]] || fail "ImagePolicy ${name}'s policy isn't semver"
    [[ "$(jq -r '.range' <<<"${policy}")" =~ ^[0-9]+\.x$ ]] ||
        fail "ImagePolicy ${name}'s semver range isn't <major>.x, e.g. 1.x, a new major version needs a pull request of its own"
    if [[ -n "${selector:-}" && "${selector}" != "{}" ]] &&
        ! jq -e --argjson s "${selector}" '.labels | contains($s)' <<<"${policy}" >/dev/null; then
        fail "the ImageUpdateAutomation's policySelector doesn't select ImagePolicy ${name}"
    fi
done < "${work}/policies.jsonl"

# The markers, as {file, path, value, policy, tag}, and the pins that must have one
for apps in "${apps_files[@]}"; do
    yq -o=json -I=0 '.. | select(tag == "!!str" and (line_comment | test("\$imagepolicy"))) |
        {"path": (path | join(".")), "value": ., "comment": line_comment}' "${apps}" |
        jq -c --arg file "${apps}" '. + {file: $file} | . + (.comment |
            capture("^\\{\"\\$imagepolicy\": \"(?<namespace>[^:\"]+):(?<policy>[^:\"]+)(?<tag>:tag)?\"\\}$") //
            {policy: null})'
    # Every pin that must have a marker, as {file, path, policy, tag}
    yq -o=json '.' "${apps}" | jq -c --arg file "${apps}" --argjson voters "${VOTERS_IMAGE_TAGS}" \
        '.spec.defaultValues.apps // [] | to_entries[] | .key as $a | .value as $app |
        ((select($app.source.sourceGitHubOrg == "pc-dae-voters" and $app.source.sourceGitHubRepo == "voters") |
            $voters | to_entries[] | select($app.config[.key] != null) |
            {pin: true, path: "spec.defaultValues.apps.\($a).config.\(.key)", policy: .value, tag: ":tag"}),
        (select($app.source.sourceGitHubOrg == "pc-dae-voters" and $app.source.sourceGitHubRepo == "voters" and
            $app.config.votersImageTag != null) |
            {unpinned: true, path: "spec.defaultValues.apps.\($a).config.votersImageTag"}),
        ($app.releases // [] | to_entries[] | .key as $r | .value as $release |
            ((select($release.chart == "./local-cluster/apps/arc-runners/chart" and $release.values.runnerImage != null) |
                {pin: true, path: "spec.defaultValues.apps.\($a).releases.\($r).values.runnerImage",
                 policy: "arc-runner", tag: null}),
            (select($release.chart == "./local-cluster/apps/claude-orchestrator/chart") |
                {pin: true, path: "spec.defaultValues.apps.\($a).releases.\($r).values.imageTag",
                 policy: "claude-orchestrator", tag: ":tag"})))) | . + {file: $file, app: $app.name}'
done > "${work}/markers.jsonl"

while read -r pin; do
    where="$(jq -r '"\(.file): \(.app), \(.path)"' <<<"${pin}")"
    want="$(jq -r '"flux-system:\(.policy)\(.tag // "")"' <<<"${pin}")"
    if ! jq -s -e --argjson p "${pin}" 'any(.[]; .pin == null and .file == $p.file and .path == $p.path and
            .policy == $p.policy and .namespace == "flux-system" and .tag == $p.tag)' "${work}/markers.jsonl" \
            >/dev/null; then
        fail "${where} has no {\"\$imagepolicy\": \"${want}\"} marker"
    fi
done < <(jq -c 'select(.pin)' "${work}/markers.jsonl")

# The settings that must have no marker
while read -r setting; do
    if jq -s -e --argjson p "${setting}" 'any(.[]; .pin == null and .unpinned == null and .file == $p.file and
            .path == $p.path)' "${work}/markers.jsonl" >/dev/null; then
        fail "$(jq -r '"\(.file): \(.app), \(.path)"' <<<"${setting}") has an {\"\$imagepolicy\"} marker: it is the tag of" \
            "every voters image without its own setting, and a release only pushes the images it changed, so give the" \
            "image its own setting, e.g. votersApiImageTag, with its image's marker instead, issue #433"
    fi
done < <(jq -c 'select(.unpinned)' "${work}/markers.jsonl")

declare -A used=()
while read -r marker; do
    where="$(jq -r '"\(.file): \(.path)"' <<<"${marker}")"
    name="$(jq -r '.policy' <<<"${marker}")"
    value="$(jq -r '.value' <<<"${marker}")"
    if [[ "${name}" == "null" ]]; then
        fail "${where}'s marker isn't {\"\$imagepolicy\": \"flux-system:<policy>[:tag]\"}: $(jq -r '.comment' <<<"${marker}")"
        continue
    fi
    policy="$(jq -c --arg n "${name}" 'select(.name == $n)' "${work}/policies.jsonl")"
    if [[ "$(jq -r '.namespace' <<<"${marker}")" != "flux-system" || -z "${policy}" ]]; then
        fail "${where}'s marker names ImagePolicy $(jq -r '"\(.namespace):\(.policy)"' <<<"${marker}"), which isn't in ${automation}"
        continue
    fi
    used[${name}]=1
    if [[ "$(jq -r '.tag' <<<"${marker}")" == ":tag" ]]; then
        tag="${value}"
    else
        image="$(jq -r '.image' <<<"${policy}")"
        if [[ "${value%:*}" != "${image}" ]]; then
            fail "${where} is ${value}, not the ImageRepository's image, ${image}:<tag>, which the automation writes"
        fi
        tag="${value##*:}"
    fi
    major="$(jq -r '.range' <<<"${policy}")"
    major="${major%.x}"
    if ! [[ "${tag}" =~ ${TAG_PATTERN} ]]; then
        fail "${where}'s tag, ${tag}, isn't an x.y.z release"
    elif [[ "${tag%%.*}" != "${major}" ]]; then
        fail "${where}'s tag, ${tag}, isn't in ImagePolicy ${name}'s range, ${major}.x, the automation would move it to ${major}.x: raise the range with the pin"
    fi
done < <(jq -c 'select(.pin == null and .unpinned == null)' "${work}/markers.jsonl")

while read -r name; do
    [[ -n "${used[${name}]:-}" ]] || fail "ImagePolicy ${name} has no marker in the apps.yaml files"
done < <(jq -r '.name' "${work}/policies.jsonl")

if [[ "${setters}" == "true" ]]; then
    "${ROOT_DIR}/bin/ci-tools.sh" kubeconform >/dev/null
    if ! "${HOME}/.local/bin/kubeconform" -strict -summary -schema-location default -schema-location \
            'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
            "${automation}"; then
        fail "${automation} isn't valid against the Flux CRDs' schemas"
    fi
    iac="${IAC_DIR:-${work}/image-automation-controller}"
    if [[ ! -d "${iac}" ]]; then
        git -c advice.detachedHead=false clone --quiet --depth 1 --branch "${IAC_VERSION}" https://github.com/fluxcd/image-automation-controller \
            "${iac}"
    fi
    cp "${ROOT_DIR}/bin/ci-image-automation/setters_test.go" "${iac}/internal/update/zz_ci_image_automation_test.go"
    # Each apps.yaml in a folder of its own, input/<n>/apps.yaml
    n=0
    for apps in "${apps_files[@]}"; do
        n=$((n + 1))
        # shellcheck disable=SC2016 # the marker, not a variable
        if grep -q '\$imagepolicy' "${apps}"; then
            mkdir -p "${work}/input/${n}"
            cp "${apps}" "${work}/input/${n}/"
        fi
    done
    if ! (cd "${iac}" && CI_INPUT="${work}/input" CI_POLICIES="$(jq -s -c '.' "${work}/policies.jsonl")" \
            go test ./internal/update -count=1 -run 'TestCIImageAutomation' -v); then
        fail "Flux's image-automation-controller ${IAC_VERSION} doesn't pick the releases or update the pins as expected"
    fi
    rm -f "${iac}/internal/update/zz_ci_image_automation_test.go"
fi

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} image automation check(s) failed" >&2
    exit 1
fi
echo "image automation checks passed, $(wc -l < "${work}/policies.jsonl") polic(ies), $(jq -c 'select(.pin == null and .unpinned == null)' "${work}/markers.jsonl" | wc -l) marker(s)"
