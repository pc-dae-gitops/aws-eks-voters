#!/usr/bin/env bash

# Tests that .envrc puts mac-k8s's bin, ${utils_dir}/bin, the clone next to this repository, first on PATH, ahead of an
# older copy of its scripts, #397: an old setup.sh found first on PATH ran an old deploy-apps.sh, which wrote stale Vault
# secrets and policies. It sources .envrc with bash, as direnv does, in a scratch copy of this repository next to a
# scratch mac-k8s, whose bin/lib.sh is either one whose add_to_path has --top, which .envrc must call, or one without,
# for which .envrc moves the folder to the top itself. Either way mac-k8s's bin must be first, once, with the rest of
# PATH kept in order and no empty entry, which would put the current folder on PATH.
# Needs git.
# Usage: bin/ci-envrc-test.sh
# Version: 1.0

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
work="$(cd "${work}" && pwd -P)"
failures=0

repo="${work}/org/aws-eks-voters"
mac_k8s="${work}/org/mac-k8s"
mkdir -p "${repo}" "${mac_k8s}/bin" "${work}/old/bin" "${work}/home"
cp "${ROOT_DIR}/.envrc" "${repo}/.envrc"
git -C "${repo}" init -q
printf '#!/usr/bin/env bash\necho old\n' > "${work}/old/bin/setup.sh"
printf '#!/usr/bin/env bash\necho current\n' > "${mac_k8s}/bin/setup.sh"
chmod +x "${work}/old/bin/setup.sh" "${mac_k8s}/bin/setup.sh"

# lib <with-top|without-top>: mac-k8s's bin/lib.sh, with an add_to_path that logs its call to ${work}/calls
function lib() {
    if [[ "$1" == "with-top" ]]; then
        cat > "${mac_k8s}/bin/lib.sh" <<'LIB'
function add_to_path() {
    echo "add_to_path $*" >> "${CALLS}"
    local top=false
    if [[ "${1:-}" == "--top" ]]; then top=true; shift; fi
    local new_path="$1"
    if [[ "${top}" == "true" ]]; then
        PATH=":${PATH}:"
        while [[ "${PATH}" == *":${new_path}:"* ]]; do PATH="${PATH//":${new_path}:"/:}"; done
        PATH="${PATH#:}"; PATH="${PATH%:}"
        PATH="${new_path}${PATH:+:${PATH}}"
    elif [[ ":${PATH}:" != *":${new_path}:"* ]]; then
        PATH="${new_path}:${PATH}"
    fi
}
LIB
    else
        # The add_to_path before --top: it only adds a folder that isn't on PATH yet, so it would leave it behind an
        # older copy, and .envrc mustn't call it
        cat > "${mac_k8s}/bin/lib.sh" <<'LIB'
function add_to_path() {
    echo "add_to_path $*" >> "${CALLS}"
    if [[ ":${PATH}:" != *":$1:"* ]]; then PATH="$1:${PATH}"; fi
}
LIB
    fi
}

# run <name> <PATH before>: sources .envrc in the scratch repository, prints PATH after it and which setup.sh is found
function run() {
    : > "${work}/calls"
    (cd "${repo}" && env -i HOME="${work}/home" CALLS="${work}/calls" PATH="$2" /bin/bash -c \
        'source .envrc > /dev/null 2>&1; echo "${PATH}"; command -v setup.sh' ) > "${work}/out" 2> "${work}/err" || {
        echo "FAIL $1: sourcing .envrc failed"; cat "${work}/err"; failures=$((failures + 1)); return 1; }
}

function fail() {
    echo "FAIL $1: $2"; echo "  PATH: $(head -1 "${work}/out")"; echo "  calls: $(cat "${work}/calls")"
    failures=$((failures + 1))
}

# check <name> <expected PATH>
function check() {
    local got found
    got="$(sed -n 1p "${work}/out")"
    found="$(sed -n 2p "${work}/out")"
    [[ "${got}" == "$2" ]] || fail "$1" "expected PATH $2"
    [[ "${found}" == "${mac_k8s}/bin/setup.sh" ]] || fail "$1" "setup.sh found at ${found}, not mac-k8s's"
}

sys="/usr/local/bin:/usr/bin:/bin"
for variant in with-top without-top; do
    lib "${variant}"
    # An older copy ahead of mac-k8s's bin, which is already on PATH further down
    if run "${variant}: behind an old copy" "${work}/old/bin:${mac_k8s}/bin:${sys}"; then
        check "${variant}: behind an old copy" "${mac_k8s}/bin:${work}/old/bin:${sys}"
    fi
    # Not on PATH yet
    if run "${variant}: not on PATH" "${work}/old/bin:${sys}"; then
        check "${variant}: not on PATH" "${mac_k8s}/bin:${work}/old/bin:${sys}"
    fi
    # On PATH twice, and already first: one entry, first
    if run "${variant}: twice" "${mac_k8s}/bin:${work}/old/bin:${mac_k8s}/bin:${mac_k8s}/bin:${sys}"; then
        check "${variant}: twice" "${mac_k8s}/bin:${work}/old/bin:${sys}"
    fi
    # Last on PATH: no empty entry left behind
    if run "${variant}: last" "${work}/old/bin:${sys}:${mac_k8s}/bin"; then
        check "${variant}: last" "${mac_k8s}/bin:${work}/old/bin:${sys}"
    fi
    if [[ "${variant}" == "with-top" ]]; then
        grep -qxF "add_to_path --top ${mac_k8s}/bin" "${work}/calls" ||
            fail "with-top" ".envrc didn't call add_to_path --top ${mac_k8s}/bin"
    else
        [[ ! -s "${work}/calls" ]] || fail "without-top" ".envrc called the old add_to_path, which won't move it up"
    fi
done

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} failure(s)"
    exit 1
fi
echo ".envrc tests passed"
