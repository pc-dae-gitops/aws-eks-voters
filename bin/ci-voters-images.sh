#!/usr/bin/env bash

# Checks that the images the clusters' pc-dae-voters/voters apps deploy are published, so no voters pod fails to pull
# its image or, worse, a new image's manifests roll out with an old image that doesn't serve what they expect, e.g. the
# management port. For every voters app in the apps.yaml files, its source's sourcePath at sourceBranch is rendered
# with kubectl kustomize, as Flux builds it, and every voters image, ${votersRegistry...}/<image>:${<setting>...}, must
# be published at the tag it gets: its own setting, e.g. ${votersApiImageTag:=${votersImageTag:=0.0.1}}, issue #433, or
# votersImageTag, when the app doesn't set it and it falls back to votersImageTag, or the image uses votersImageTag.
# Only Docker Hub registries, docker.io/<account>, are checked, through Docker Hub's API, a corporate registry or mirror
# isn't reachable from CI and is reported as skipped.
# Needs yq, kubectl, git and curl. Clones each voters app's source repository, which must be public, unless
# SOURCE_REPOS_DIR is set to a folder with clones at <org>/<repository>/<branch>, as for bin/ci-apps.sh.
# DOCKER_HUB_API, default https://hub.docker.com/v2, is Docker Hub's API, for the tests.
# Usage: bin/ci-voters-images.sh [<apps.yaml>...]
#   Default: local-cluster/apps/inputs/apps.yaml and target-cluster/apps/inputs/apps.yaml.
# Version: 1.1

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
DOCKER_HUB_API="${DOCKER_HUB_API:-https://hub.docker.com/v2}"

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

# source_repo <server> <org> <repository> <branch>: a clone of the branch, prints its path
function source_repo() {
    local dir
    if [[ -n "${SOURCE_REPOS_DIR:-}" ]]; then
        echo "${SOURCE_REPOS_DIR}/$2/$3/$4"
        return
    fi
    dir="${work}/sources/$2/$3/$4"
    if [[ ! -d "${dir}" ]]; then
        GIT_TERMINAL_PROMPT=0 git clone --quiet --depth 1 --branch "$4" "https://$1/$2/$3.git" "${dir}" >&2
    fi
    echo "${dir}"
}

checked=0
for apps in "${apps_files[@]}"; do
    # One "<index> <app> <server> <org> <repository> <branch> <sourcePath> <votersRegistry>" line per voters app
    yq -r '.spec.defaultValues.apps // [] | to_entries | .[] |
        select(.value.source.sourceGitHubOrg == "pc-dae-voters" and .value.source.sourceGitHubRepo == "voters") |
        [.key, .value.name, .value.source.sourceGitServer // "github.com", .value.source.sourceGitHubOrg,
            .value.source.sourceGitHubRepo, .value.source.sourceBranch // "main", .value.source.sourcePath // "-",
            .value.config.votersRegistry // "-"] | join(" ")' "${apps}" > "${work}/voters-apps"

    while read -r index app server org repository branch path registry; do
        [[ -n "${app}" ]] || continue
        where="${apps}: ${app}"
        if [[ "${path}" == "-" || "${registry}" == "-" ]]; then
            fail "${where} doesn't set source.sourcePath or config.votersRegistry"
            continue
        fi
        if ! repo="$(source_repo "${server}" "${org}" "${repository}" "${branch}")" || [[ ! -d "${repo}/${path}" ]]; then
            fail "${where}: no ${path} in ${org}/${repository} ${branch}"
            continue
        fi
        if ! kubectl kustomize "${repo}/${path}" > "${work}/rendered.yaml" 2> "${work}/kustomize.log"; then
            cat "${work}/kustomize.log" >&2
            fail "${where}: kubectl kustomize ${path} of ${org}/${repository} ${branch}"
            continue
        fi
        # One "<image> <setting> <fallback>" line per ${votersRegistry...}/<image>:${<setting>...}, <fallback>
        # votersImageTag when it is ${<setting>:=${votersImageTag...}}, otherwise -
        grep -oE '\$\{votersRegistry(:=[^}]*)?\}/[a-z0-9._-]+:\$\{[A-Za-z0-9_]*ImageTag(:=\$\{votersImageTag)?' \
            "${work}/rendered.yaml" |
            sed -E 's#^[^/]*/([^:]+):\$\{([A-Za-z0-9_]+)(:=\$\{(votersImageTag))?$#\1 \2 \4#' |
            awk '{print $1, $2, ($3 == "" ? "-" : $3)}' | sort -u > "${work}/images" || true
        if [[ ! -s "${work}/images" ]]; then
            fail "${where}: ${path} of ${org}/${repository} ${branch} has no \${votersRegistry}/<image>:\${<image tag>} image"
            continue
        fi
        if ! [[ "${registry}" =~ ^docker\.io/([a-z0-9._-]+)$ ]]; then
            echo "SKIP: ${where}: votersRegistry ${registry} isn't Docker Hub, docker.io/<account>, its images aren't checked"
            continue
        fi
        account="${BASH_REMATCH[1]}"
        while read -r image setting fallback; do
            # The tag the image gets: its setting, or the setting it falls back to
            tag="$(yq -r ".spec.defaultValues.apps[${index}].config.${setting} // \"\"" "${apps}")"
            used="${setting}"
            if [[ -z "${tag}" && "${fallback}" != "-" ]]; then
                tag="$(yq -r ".spec.defaultValues.apps[${index}].config.${fallback} // \"\"" "${apps}")"
                used="${fallback}"
            fi
            if [[ -z "${tag}" ]]; then
                missing="config.${setting}"
                [[ "${fallback}" == "-" ]] || missing+=" or config.${fallback}"
                fail "${where} doesn't set ${missing}, the tag of ${image} in ${path}"
                continue
            fi
            checked=$((checked + 1))
            status="$(curl -s -o /dev/null -w '%{http_code}' \
                "${DOCKER_HUB_API}/repositories/${account}/${image}/tags/${tag}" || true)"
            if [[ "${status}" != "200" ]]; then
                fail "${where}: ${registry}/${image}:${tag}, its ${used}, isn't published on Docker Hub (HTTP ${status})," \
                    "the app's ${path} deploys it, raise ${used} only once the voters repository's CD has pushed it"
            fi
        done < "${work}/images"
    done < "${work}/voters-apps"
done

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} voters image check(s) failed" >&2
    exit 1
fi
echo "voters image checks passed, ${checked} image(s) published"
