#!/usr/bin/env bash

# Installs the pinned tools the CI scripts use into ~/.local/bin, from each tool's own releases or package registry, if
# they aren't there. yamllint is installed in a Python virtual environment, markdownlint-cli2 with npm, so they need
# python3 and npm.
# envsubst is a8m/envsubst, the one the README's prerequisites install, which mac-k8s's scripts render templates with.
# Usage: bin/ci-tools.sh <tool>... (kubeconform, actionlint, shellcheck, yamllint, markdownlint-cli2, envsubst)
# Version: 1.1

set -euo pipefail

KUBECONFORM_VERSION="${KUBECONFORM_VERSION:-0.8.0}"
ACTIONLINT_VERSION="${ACTIONLINT_VERSION:-1.7.12}"
SHELLCHECK_VERSION="${SHELLCHECK_VERSION:-0.12.0}"
YAMLLINT_VERSION="${YAMLLINT_VERSION:-1.38.0}"
MARKDOWNLINT_CLI2_VERSION="${MARKDOWNLINT_CLI2_VERSION:-0.24.2}"
ENVSUBST_VERSION="${ENVSUBST_VERSION:-1.4.3}"

BIN_DIR="${HOME}/.local/bin"
TOOLS_DIR="${HOME}/.local/share/ci-tools"
mkdir -p "${BIN_DIR}"

case "$(uname -m)" in
    x86_64 | amd64) arch=amd64; shellcheck_arch=x86_64; envsubst_arch=x86_64 ;;
    aarch64 | arm64) arch=arm64; shellcheck_arch=aarch64; envsubst_arch=arm64 ;;
    *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

for tool in "$@"; do
    if [[ -x "${BIN_DIR}/${tool}" ]]; then
        continue
    fi
    case "${tool}" in
        kubeconform)
            curl -fsSL "https://github.com/yannh/kubeconform/releases/download/v${KUBECONFORM_VERSION}/kubeconform-linux-${arch}.tar.gz" \
                | tar -xz -C "${tmp}" kubeconform
            install -m 755 "${tmp}/kubeconform" "${BIN_DIR}/kubeconform" ;;
        actionlint)
            curl -fsSL "https://github.com/rhysd/actionlint/releases/download/v${ACTIONLINT_VERSION}/actionlint_${ACTIONLINT_VERSION}_linux_${arch}.tar.gz" \
                | tar -xz -C "${tmp}" actionlint
            install -m 755 "${tmp}/actionlint" "${BIN_DIR}/actionlint" ;;
        shellcheck)
            curl -fsSL "https://github.com/koalaman/shellcheck/releases/download/v${SHELLCHECK_VERSION}/shellcheck-v${SHELLCHECK_VERSION}.linux.${shellcheck_arch}.tar.gz" \
                | tar -xz -C "${tmp}"
            install -m 755 "${tmp}/shellcheck-v${SHELLCHECK_VERSION}/shellcheck" "${BIN_DIR}/shellcheck" ;;
        yamllint)
            python3 -m venv "${TOOLS_DIR}/yamllint"
            "${TOOLS_DIR}/yamllint/bin/pip" install --quiet --disable-pip-version-check "yamllint==${YAMLLINT_VERSION}"
            ln -sf "${TOOLS_DIR}/yamllint/bin/yamllint" "${BIN_DIR}/yamllint" ;;
        markdownlint-cli2)
            npm install --silent --no-fund --no-audit --prefix "${TOOLS_DIR}/markdownlint-cli2" \
                "markdownlint-cli2@${MARKDOWNLINT_CLI2_VERSION}"
            ln -sf "${TOOLS_DIR}/markdownlint-cli2/node_modules/.bin/markdownlint-cli2" "${BIN_DIR}/markdownlint-cli2" ;;
        envsubst)
            curl -fsSL -o "${tmp}/envsubst" \
                "https://github.com/a8m/envsubst/releases/download/v${ENVSUBST_VERSION}/envsubst-Linux-${envsubst_arch}"
            install -m 755 "${tmp}/envsubst" "${BIN_DIR}/envsubst" ;;
        *) echo "unknown tool: ${tool}" >&2; exit 1 ;;
    esac
done
