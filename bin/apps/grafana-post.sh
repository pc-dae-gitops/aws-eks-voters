#!/usr/bin/env bash

# The grafana app's post-deploy script, which mac-k8s's deploy-apps.sh runs after it writes the app's Vault secrets,
# policy and role, see "deploy" in README.md and pc-dae-gitops/mac-k8s#207.
#
# The app's PushSecrets write its { pushed: true } secrets to Vault, e.g. the Claude agent's Grafana Viewer token, at
# apps/grafana/claude-grafana-viewer-token, #330. External Secrets' Vault provider only overwrites a KV v2 secret whose
# custom metadata has managed-by: external-secrets, the mark it leaves when it creates one. It refuses any other
# secret with "secret not managed by external-secrets". A deploy-apps.sh older than pc-dae-gitops/mac-k8s#179 wrote
# the { pushed: true } marker itself, as a "pushed" key, so the PushSecret never wrote the token. The claude-* runners
# then got a "pushed" variable rather than GRAFANA_SERVICE_ACCOUNT_TOKEN, and the agent's Grafana MCP server got 401s,
# #397.
#
# For each of the app's PushSecrets in its namespace, at a remoteKey of apps/<app>/<name>, this deletes that Vault
# secret only when it exists and External Secrets didn't write it, then asks the PushSecret to sync again, so it writes
# the secret at once. A secret External Secrets wrote, or one that doesn't exist yet, is left alone. It needs the
# deploy-apps.sh environment: a Vault session that can read and delete the path's metadata, e.g. the root token, a
# kubeconfig for the cluster, and appName, nameSpace, VAULT_KV_MOUNT and VAULT_SECRETS_PREFIX. Needs vault, kubectl and
# jq. Safe to run again: once External Secrets has written the secrets it changes nothing.
# Usage: bin/apps/grafana-post.sh, run by deploy-apps.sh

set -euo pipefail

app="${appName:?appName must be set, deploy-apps.sh exports it}"
namespace="${nameSpace:?nameSpace must be set, deploy-apps.sh exports it}"
mount="${VAULT_KV_MOUNT:?VAULT_KV_MOUNT must be set, deploy-apps.sh exports it}"
prefix="${VAULT_SECRETS_PREFIX:-}"
err="$(mktemp)"
trap 'rm -f "${err}"' EXIT

# The PushSecrets and the remote keys they write, one "<pushsecret> <remoteKey>" line each. No PushSecret CRD or none in
# the namespace yet, e.g. before Flux has deployed the app on a new cluster, means nothing can be stale
if ! pushsecrets="$(kubectl get pushsecrets.external-secrets.io -n "${namespace}" -o json 2>/dev/null)"; then
    echo "${app}: no PushSecrets in ${namespace}, or no PushSecret CRD yet, nothing to check"
    exit 0
fi
refs="$(jq -r '.items[] | .metadata.name as $n | (.spec.data // [])[] | .match.remoteRef.remoteKey // empty |
    $n + " " + .' <<< "${pushsecrets}" | sort -u)"

while read -r pushsecret remote_key; do
    [[ -z "${pushsecret}" ]] && continue
    # Only the app's own pushed secrets, the one path per secret deploy-apps.sh's policy lets the PushSecret write
    if [[ ! "${remote_key}" =~ ^apps/${app}/[A-Za-z0-9._-]+$ ]]; then
        echo "${app}: PushSecret ${pushsecret} writes ${remote_key}, not an apps/${app}/<name> path, skipped"
        continue
    fi
    path="${mount}/${prefix}${remote_key}"
    if ! metadata="$(vault kv metadata get -format=json "${path}" 2>"${err}")"; then
        if grep -q 'No value found' "${err}"; then
            echo "${app}: ${path} isn't in Vault yet, PushSecret ${pushsecret} will write it"
            continue
        fi
        cat "${err}" >&2
        echo "ERROR: ${app}: can't read ${path}'s metadata from Vault" >&2
        exit 1
    fi
    manager="$(jq -r '.data.custom_metadata["managed-by"] // ""' <<< "${metadata}")"
    if [[ "${manager}" == "external-secrets" ]]; then
        echo "${app}: ${path} is External Secrets', PushSecret ${pushsecret} keeps it up to date"
        continue
    fi
    echo "${app}: ${path} wasn't written by External Secrets, managed-by \"${manager}\", deleting it so PushSecret ${pushsecret} can write it"
    vault kv metadata delete "${path}" >/dev/null
    # Changing an annotation makes External Secrets reconcile the PushSecret now, rather than at its next retry
    kubectl annotate pushsecrets.external-secrets.io "${pushsecret}" -n "${namespace}" \
        "force-sync=$(date +%s)" --overwrite >/dev/null
    echo "${app}: asked PushSecret ${pushsecret} to sync again"
done <<< "${refs}"
