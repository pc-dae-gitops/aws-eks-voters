#!/usr/bin/env bash

# Checks the YAML files under local-cluster, target-cluster and resources, or the files given: each must parse, with
# yq, and pass yamllint, with the rules in .yamllint.yaml. Installs yamllint with bin/ci-tools.sh, needs yq.
# Usage: bin/ci-yaml.sh [<file>...]
# Version: 1.0

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"

"${ROOT_DIR}/bin/ci-tools.sh" yamllint
PATH="${HOME}/.local/bin:${PATH}"

cd "${ROOT_DIR}"
if [[ $# -gt 0 ]]; then
    files=("$@")
else
    mapfile -t files < <(git ls-files -- 'local-cluster/*.yaml' 'local-cluster/*.yml' 'target-cluster/*.yaml' \
        'target-cluster/*.yml' 'resources/*.yaml' 'resources/*.yml')
fi
if [[ ${#files[@]} -eq 0 ]]; then
    echo "no YAML files to check"
    exit 0
fi

failures=0
for file in "${files[@]}"; do
    if ! yq --exit-status 'true' "${file}" >/dev/null; then
        echo "FAIL: ${file} doesn't parse" >&2
        failures=$((failures + 1))
    fi
done

if ! yamllint --strict --config-file "${ROOT_DIR}/.yamllint.yaml" --format colored "${files[@]}"; then
    failures=$((failures + 1))
fi

if [[ "${failures}" -gt 0 ]]; then
    echo "YAML checks failed" >&2
    exit 1
fi
echo "YAML checks passed, ${#files[@]} file(s)"
