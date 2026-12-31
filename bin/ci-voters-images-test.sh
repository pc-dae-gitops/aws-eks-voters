#!/usr/bin/env bash

# Tests bin/ci-voters-images.sh offline, against a sample voters source repository and a local stand-in for Docker Hub's
# API: it passes when every ${votersRegistry}/<image>:${<image tag>} image the app's sourcePath deploys is published
# at the tag it gets, its own setting, e.g. votersApiImageTag, or else votersImageTag, issue #433, skips a registry that
# isn't Docker Hub, and fails when an image's tag isn't published, the sourcePath is missing or deploys no such image,
# or the app sets neither the image's setting nor votersImageTag.
# Needs python3, kubectl, yq and curl.
# Usage: bin/ci-voters-images-test.sh
# Version: 1.1

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
work="$(mktemp -d)"
server_pid=""
function cleanup() {
    if [[ -n "${server_pid}" ]]; then kill "${server_pid}" 2>/dev/null || true; fi
    rm -rf "${work}"
}
trap cleanup EXIT

# The sample source, pc-dae-voters/voters main, with deploy/eks deploying two images, voters-api with its own setting,
# votersApiImageTag, falling back to votersImageTag, and voters-sim-api with votersImageTag, and deploy/none none
source="${work}/sources/pc-dae-voters/voters/main"
mkdir -p "${source}/deploy/eks" "${source}/deploy/none"
# shellcheck disable=SC2016 # the variables are for Flux to substitute
printf '%s\n' 'apiVersion: v1' 'kind: Pod' 'metadata:' '  name: api' 'spec:' '  containers:' '    - name: api' \
    '      image: ${votersRegistry:=localhost:5001}/voters-api:${votersApiImageTag:=${votersImageTag:=0.0.1}}' '    - name: sim' \
    '      image: ${votersRegistry:=localhost:5001}/voters-sim-api:${votersImageTag:=0.0.1}' '    - name: debug' \
    '      image: postgres:17' > "${source}/deploy/eks/pod.yaml"
printf '%s\n' 'apiVersion: kustomize.config.k8s.io/v1beta1' 'kind: Kustomization' 'resources:' '  - pod.yaml' \
    > "${source}/deploy/eks/kustomization.yaml"
printf '%s\n' 'apiVersion: v1' 'kind: Pod' 'metadata:' '  name: other' 'spec:' '  containers:' '    - name: other' \
    '      image: postgres:17' > "${source}/deploy/none/pod.yaml"
printf '%s\n' 'apiVersion: kustomize.config.k8s.io/v1beta1' 'kind: Kustomization' 'resources:' '  - pod.yaml' \
    > "${source}/deploy/none/kustomization.yaml"

# Docker Hub's API stand-in: <api>/repositories/<account>/<image>/tags/<tag> is 200 for the published tags, 404 otherwise
api="${work}/api"
for image in voters-api voters-sim-api; do
    mkdir -p "${api}/repositories/example/${image}/tags"
    echo '{}' > "${api}/repositories/example/${image}/tags/1.0.0"
done
echo '{}' > "${api}/repositories/example/voters-api/tags/0.9.0"
echo '{}' > "${api}/repositories/example/voters-api/tags/1.1.0"
port="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
python3 -I -m http.server --bind 127.0.0.1 --directory "${api}" "${port}" > "${work}/server.log" 2>&1 &
server_pid=$!
for _ in $(seq 50); do
    curl -s -o /dev/null "http://127.0.0.1:${port}/" && break
    sleep 0.1
done

# voters_apps <name> <sourcePath> <config YAML, indented for an app's config>: an apps.yaml with a voters app
function voters_apps() {
    cat > "${work}/$1.yaml" <<APPS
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
          sourcePath: $2
        config:
$3
      - name: other
        namespace: other
APPS
    echo "${work}/$1.yaml"
}

failures=0
# expect <pass|fail> <description> <apps.yaml> [<output it must have>]
function expect() {
    local want="$1" description="$2" apps="$3" output="${4:-}" got=pass
    SOURCE_REPOS_DIR="${work}/sources" DOCKER_HUB_API="http://127.0.0.1:${port}" \
        "${ROOT_DIR}/bin/ci-voters-images.sh" "${apps}" > "${work}/output" 2>&1 || got=fail
    if [[ "${got}" != "${want}" ]] || { [[ -n "${output}" ]] && ! grep -qF -- "${output}" "${work}/output"; }; then
        echo "FAIL: ${description}: expected ${want}${output:+ with \"${output}\"}, got ${got}" >&2
        sed 's/^/    /' "${work}/output" >&2
        failures=$((failures + 1))
    fi
}

expect pass "every image published" "$(voters_apps published deploy/eks \
    '          votersRegistry: docker.io/example
          votersImageTag: "1.0.0"')" "2 image(s) published"
expect fail "one image's tag not published" "$(voters_apps partly deploy/eks \
    '          votersRegistry: docker.io/example
          votersImageTag: "0.9.0"')" "docker.io/example/voters-sim-api:0.9.0, its votersImageTag, isn't published"
expect fail "no image's tag published" "$(voters_apps unpublished deploy/eks \
    '          votersRegistry: docker.io/example
          votersImageTag: "2.0.0"')" "2 voters image check(s) failed"
expect pass "a registry that isn't Docker Hub is skipped" "$(voters_apps corporate deploy/eks \
    '          votersRegistry: registry.example.com/example
          votersImageTag: "2.0.0"')" "SKIP: "
expect fail "a sourcePath that isn't in the source" "$(voters_apps missing deploy/missing \
    '          votersRegistry: docker.io/example
          votersImageTag: "1.0.0"')" "no deploy/missing in pc-dae-voters/voters main"
expect fail "a sourcePath with no voters image" "$(voters_apps none deploy/none \
    '          votersRegistry: docker.io/example
          votersImageTag: "1.0.0"')" "has no"
expect fail "no votersImageTag" "$(voters_apps no-tag deploy/eks \
    '          votersRegistry: docker.io/example')" "doesn't set config.votersApiImageTag or config.votersImageTag"
expect pass "an image with its own setting is checked at it" "$(voters_apps own-tag deploy/eks \
    '          votersRegistry: docker.io/example
          votersApiImageTag: "1.1.0"
          votersImageTag: "1.0.0"')" "2 image(s) published"
expect fail "an image's own setting isn't published, though votersImageTag is" "$(voters_apps own-missing deploy/eks \
    '          votersRegistry: docker.io/example
          votersApiImageTag: "1.2.0"
          votersImageTag: "1.0.0"')" "docker.io/example/voters-api:1.2.0, its votersApiImageTag, isn't published"
expect fail "an image without its own setting is checked at votersImageTag" "$(voters_apps fallback deploy/eks \
    '          votersRegistry: docker.io/example
          votersApiImageTag: "1.1.0"
          votersImageTag: "1.1.0"')" "docker.io/example/voters-sim-api:1.1.0, its votersImageTag, isn't published"
expect fail "a setting the image's manifest doesn't use is ignored" "$(voters_apps other-image \
    deploy/eks '          votersRegistry: docker.io/example
          votersSimApiImageTag: "1.0.0"
          votersImageTag: "1.1.0"')" "voters-sim-api:1.1.0, its votersImageTag, isn't published"
expect pass "no voters app" "$(voters_apps no-voters deploy/eks '          votersImageTag: "1.0.0"' |
    xargs sed -i 's/sourceGitHubRepo: voters/sourceGitHubRepo: other/' && echo "${work}/no-voters.yaml")" \
    "0 image(s) published"

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} test(s) failed" >&2
    exit 1
fi
echo "bin/ci-voters-images.sh tests passed"
