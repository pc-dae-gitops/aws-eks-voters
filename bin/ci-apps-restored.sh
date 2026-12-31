#!/usr/bin/env bash

# Checks the apps a cluster has commented out, so they still work when they're restored: an apps.yaml with
# "    apps: []" followed by a commented out "#    apps:" list, e.g. target-cluster's while the EKS cluster's AWS account
# is over budget, is restored as its comment says, by removing "apps: []" and the leading # of the lines below it,
# then checked with bin/ci-apps.sh, in a copy of the cluster's folder with its cluster-config. The cluster-config's
# pc-dae-claude-mon App IDs, claudeMonAppId and claudeMonAppInstallId, which setup.sh writes from the owner's
# environment, get test numbers in the copy when they're empty, as the grafana chart refuses to render without them.
# Then, when the grafana app turns on alerting.github, checks the rendered External Secrets
# GithubAccessToken generator and ExternalSecret: the cluster-config's App IDs, a token limited to Contents write on this
# cluster's repository, one contact point, github-<GitHubRepo>, sending to that repository's dispatches API, and a policy
# routing the cluster's clusterName to it. When the grafana app turns on alerting.rules, checks the rendered alert rules,
# the upstream chart's alerting."rules.yaml": a rule group with rules, none paused or sending to a contact point of its
# own, so the policy routes them, every metrics query on the data source alerting.rules.datasource names, or
# datasources.default, which the chart provisions with that uid, every logs query on alerting.rules.logsDatasource,
# default loki, a provisioned Loki data source, the logs rules' thresholds alerting.rules.logs sets, in the
# rendered KubePodLogErrors and KubePodLogWarnings rules, and the resource rules' thresholds alerting.rules.resources
# sets, in the rendered KubeContainerCPUHigh, KubeContainerMemoryHigh, KubeNodeCPUHigh and KubeNodeMemoryHigh rules'
# for, query and summary. When the otel app's otel-cluster release sends to targets.victoriametrics, VictoriaMetrics or
# Mimir, and the cluster has the voters app, checks otel-cluster scrapes the voters app's namespace, podAnnotationScrape,
# and the rendered collector config: a kubernetes-pods job in the prometheus/victoriametrics receiver, on the namespaces
# and at the interval podAnnotationScrape sets, and that receiver in the metrics/victoriametrics pipeline. apps.yaml
# files with no commented out list get the grafana and otel checks only, on their apps as they are, when they have the
# grafana or otel app.
# Needs what bin/ci-apps.sh needs.
# Usage: bin/ci-apps-restored.sh [--policy-only] [<apps.yaml>...]
#   Default: local-cluster/apps/inputs/apps.yaml and target-cluster/apps/inputs/apps.yaml. --policy-only is passed to
#   bin/ci-apps.sh and skips the grafana checks, it needs no network.
# Version: 1.5

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
# Test values for config left empty in the commented out apps
TEST_APP_ID="1234567"
TEST_INSTALL_ID="7654321"

policy_only=()
if [[ "${1:-}" == "--policy-only" ]]; then
    policy_only=(--policy-only)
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

# check <description> <expected> <actual>
function check() {
    [[ "$2" == "$3" ]] || fail "$1: expected \"$2\", got \"$3\""
}

# grafana <apps.yaml> <cluster-config.yaml> <bin/ci-apps.sh's work folder>: the grafana app's GitHub alerting
function grafana() {
    local apps="$1" cluster_config="$2" out="$3/grafana-grafana/chart.yaml"
    local org repo cluster app_id install_id generator secret contactpoints policies
    if [[ "$(yq -r '.spec.defaultValues.apps[] | select(.name == "grafana") | .releases[] |
        select(.name == "grafana") | .values.alerting.github.enabled // false' "${apps}")" != "true" ]]; then
        return
    fi
    echo "--- ${apps}: grafana, GitHub alerting"
    if [[ ! -f "${out}" ]]; then
        fail "${apps}: grafana wasn't rendered"
        return
    fi
    org="$(yq -r '.data.GitHubOrg' "${cluster_config}")"
    repo="$(yq -r '.data.GitHubRepo' "${cluster_config}")"
    cluster="$(yq -r '.data.clusterName' "${cluster_config}")"
    app_id="$(yq -r '.data.claudeMonAppId' "${cluster_config}")"
    install_id="$(yq -r '.data.claudeMonAppInstallId' "${cluster_config}")"

    generator="$(yq ea 'select(.kind == "GithubAccessToken")' "${out}")"
    check "${apps}: the generator's appID" "${app_id}" "$(yq -r '.spec.appID' <<<"${generator}")"
    check "${apps}: the generator's installID" "${install_id}" "$(yq -r '.spec.installID' <<<"${generator}")"
    check "${apps}: the generator's permissions" '{"contents":"write"}' "$(yq -o json -I0 '.spec.permissions' <<<"${generator}")"
    check "${apps}: the generator's repositories" "[\"${repo}\"]" "$(yq -o json -I0 '.spec.repositories' <<<"${generator}")"
    check "${apps}: the generator's private key" "github-alerts-app/private-key" \
        "$(yq -r '.spec.auth.privateKey.secretRef | .name + "/" + .key' <<<"${generator}")"
    # The private key Secret is one of the app's secrets, which mac-k8s makes a Secret of the same name
    # shellcheck disable=SC2016 # the literal variable, which deploy-apps.sh substitutes
    [[ "$(yq -r '.spec.defaultValues.apps[] | select(.name == "grafana") | .secrets["github-alerts-app"]["private-key"] // ""' \
        "${apps}")" == '${GITHUB_CLAUDE_MON_APP_PRIVATE_KEY}' ]] ||
        fail "${apps}: grafana has no github-alerts-app secret with private-key: \${GITHUB_CLAUDE_MON_APP_PRIVATE_KEY}"

    secret="$(yq ea 'select(.kind == "ExternalSecret" and .metadata.name == "grafana-github-alerting")' "${out}")"
    contactpoints="$(yq -r '.spec.target.template.data["github-contactpoints.yaml"]' <<<"${secret}")"
    policies="$(yq -r '.spec.target.template.data["github-policies.yaml"]' <<<"${secret}")"
    check "${apps}: the contact points" "github-${repo}" "$(yq -r '[.contactPoints[].name] | join(",")' <<<"${contactpoints}")"
    check "${apps}: the contact point's URL" "https://api.github.com/repos/${org}/${repo}/dispatches" \
        "$(yq -r '.contactPoints[0].receivers[0].settings.url' <<<"${contactpoints}")"
    check "${apps}: the policy's routes" "cluster = ${cluster} -> github-${repo}" \
        "$(yq -r '.policies[0].routes[] | (.object_matchers[] | join(" ")) + " -> " + .receiver' <<<"${policies}")"
    check "${apps}: the policy's default" "github-${repo}" "$(yq -r '.policies[0].receiver' <<<"${policies}")"
}

# rules <apps.yaml> <bin/ci-apps.sh's work folder>: the grafana app's Kubernetes alert rules
function rules() {
    local apps="$1" out="$2/grafana-grafana/chart.yaml" values want hr rules_yaml
    values="$(yq '.spec.defaultValues.apps[] | select(.name == "grafana") | .releases[] | select(.name == "grafana") |
        .values' "${apps}")"
    if [[ "$(yq -r '.alerting.rules.enabled // false' <<<"${values}")" != "true" ]]; then
        return
    fi
    echo "--- ${apps}: grafana, alert rules"
    if [[ ! -f "${out}" ]]; then
        fail "${apps}: grafana wasn't rendered"
        return
    fi
    want="$(yq -r '.alerting.rules.datasource // "" | select(. != "")' <<<"${values}")"
    [[ -n "${want}" ]] || want="$(yq -r '.datasources.default // ""' <<<"${values}")"
    hr="$(yq ea 'select(.kind == "HelmRelease" and .spec.values.alerting["rules.yaml"] != null) | .spec.values' "${out}")"
    rules_yaml="$(yq '.alerting["rules.yaml"]' <<<"${hr}")"
    if [[ -z "${rules_yaml}" || "${rules_yaml}" == "null" ]]; then
        fail "${apps}: grafana's HelmRelease has no alerting.\"rules.yaml\""
        return
    fi
    check "${apps}: the alert rules' data source is provisioned" "${want}" \
        "$(WANT="${want}" yq -r '.datasources["datasources.yaml"].datasources[] | select(.uid == strenv(WANT)) | .uid' <<<"${hr}")"
    [[ "$(yq '[.groups[].rules[]] | length' <<<"${rules_yaml}")" -gt 0 ]] || fail "${apps}: grafana has no alert rules"
    check "${apps}: the metrics alert rules' data sources" "[\"${want}\"]" \
        "$(yq -o json -I0 '[.groups[].rules[].data[] | select(.datasourceUid != "__expr__" and
            .model.datasource.type != "loki") | .datasourceUid] | unique' <<<"${rules_yaml}")"
    # The logs rules query alerting.rules.logsDatasource, default loki, a provisioned Loki data source, "" leaves them out
    local logs_uid logs_want
    logs_uid=loki
    if [[ "$(yq -r '.alerting.rules | has("logsDatasource")' <<<"${values}")" == "true" ]]; then
        logs_uid="$(yq -r '.alerting.rules.logsDatasource // ""' <<<"${values}")"
    fi
    logs_want="[]"
    [[ -z "${logs_uid}" ]] || logs_want="[\"${logs_uid}\"]"
    check "${apps}: the logs alert rules' data sources" "${logs_want}" \
        "$(yq -o json -I0 '[.groups[].rules[].data[] | select(.model.datasource.type == "loki") | .datasourceUid] |
            unique' <<<"${rules_yaml}")"
    [[ -z "${logs_uid}" ]] || check "${apps}: the logs alert rules' data source is a provisioned Loki one" "loki" \
        "$(UID_="${logs_uid}" yq -r '.datasources["datasources.yaml"].datasources[] | select(.uid == strenv(UID_)) | .type' \
            <<<"${hr}")"
    check "${apps}: paused alert rules" "[]" "$(yq -o json -I0 '[.groups[].rules[] | select(.isPaused == true) | .title]' \
        <<<"${rules_yaml}")"
    check "${apps}: alert rules with their own contact point" "[]" \
        "$(yq -o json -I0 '[.groups[].rules[] | select(.notification_settings != null) | .title]' <<<"${rules_yaml}")"
    # The logs rules' thresholds the apps set, alerting.rules.logs.<kind>, in the rendered rule: its for, its LogQL
    # range, [window], and its threshold, > count
    local kind title want_window want_count want_for rule expr
    for kind in $(yq -r '.alerting.rules.logs // {} | keys | .[]' <<<"${values}"); do
        case "${kind}" in
            errors) title=KubePodLogErrors ;;
            warnings) title=KubePodLogWarnings ;;
            *) fail "${apps}: alerting.rules.logs.${kind} isn't errors or warnings"; continue ;;
        esac
        want_window="$(KIND="${kind}" yq -r '.alerting.rules.logs[strenv(KIND)].window // ""' <<<"${values}")"
        want_count="$(KIND="${kind}" yq -r '.alerting.rules.logs[strenv(KIND)].count // ""' <<<"${values}")"
        want_for="$(KIND="${kind}" yq -r '.alerting.rules.logs[strenv(KIND)].for // ""' <<<"${values}")"
        rule="$(TITLE="${title}" yq '.groups[].rules[] | select(.title == strenv(TITLE))' <<<"${rules_yaml}")"
        if [[ -z "${rule}" ]]; then
            fail "${apps}: alerting.rules.logs.${kind} is set but there is no ${title} rule"
            continue
        fi
        expr="$(yq -r '.data[] | select(.datasourceUid != "__expr__") | .model.expr' <<<"${rule}")"
        [[ -z "${want_for}" ]] || check "${apps}: ${title}'s for" "${want_for}" "$(yq -r '.for' <<<"${rule}")"
        [[ -z "${want_window}" || "${expr}" == *"[${want_window}]"* ]] ||
            fail "${apps}: ${title}'s query doesn't count over [${want_window}]"
        [[ -z "${want_count}" ]] || check "${apps}: ${title}'s threshold" "> ${want_count}" \
            "$(tail -n 1 <<<"${expr}" | sed -E 's/^.*\) (> [0-9]+)$/\1/')"
    done
    # The resource rules' thresholds the apps set, alerting.rules.resources.<name>, in the rendered rule: its for, its
    # query's threshold, > percent / 100, and its summary's percentage
    local name want_percent want_ratio
    for name in $(yq -r '.alerting.rules.resources // {} | keys | .[]' <<<"${values}"); do
        case "${name}" in
            containerCPU) title=KubeContainerCPUHigh ;;
            containerMemory) title=KubeContainerMemoryHigh ;;
            nodeCPU) title=KubeNodeCPUHigh ;;
            nodeMemory) title=KubeNodeMemoryHigh ;;
            *) fail "${apps}: alerting.rules.resources.${name} isn't containerCPU, containerMemory, nodeCPU or nodeMemory"
                continue ;;
        esac
        want_percent="$(NAME="${name}" yq -r '.alerting.rules.resources[strenv(NAME)].percent // ""' <<<"${values}")"
        want_for="$(NAME="${name}" yq -r '.alerting.rules.resources[strenv(NAME)].for // ""' <<<"${values}")"
        rule="$(TITLE="${title}" yq '.groups[].rules[] | select(.title == strenv(TITLE))' <<<"${rules_yaml}")"
        if [[ -z "${rule}" ]]; then
            fail "${apps}: alerting.rules.resources.${name} is set but there is no ${title} rule"
            continue
        fi
        [[ -z "${want_for}" ]] || check "${apps}: ${title}'s for" "${want_for}" "$(yq -r '.for' <<<"${rule}")"
        if [[ -n "${want_percent}" ]]; then
            want_ratio="$(awk -v p="${want_percent}" 'BEGIN { printf "%g", p / 100 }')"
            expr="$(yq -r '.data[] | select(.datasourceUid != "__expr__") | .model.expr' <<<"${rule}")"
            check "${apps}: ${title}'s threshold" "> ${want_ratio}" \
                "$(tail -n 1 <<<"${expr}" | sed -E 's/^.*(> [0-9.]+)$/\1/')"
            [[ "$(yq -r '.annotations.summary' <<<"${rule}")" == *"${want_percent}%"* ]] ||
                fail "${apps}: ${title}'s summary doesn't say ${want_percent}%"
        fi
    done
}

# scrape <apps.yaml> <bin/ci-apps.sh's work folder>: otel-cluster scrapes the voters app's annotated pods
function scrape() {
    local apps="$1" dir="$2/otel-otel-cluster" values voters_ns config job
    [[ -f "${dir}/values.yaml" ]] || return 0
    values="${dir}/values.yaml"
    [[ "$(yq -r '.targets.victoriametrics.enabled // false' "${values}")" == "true" ]] || return 0
    echo "--- ${apps}: otel-cluster, the apps' pods scrape"
    voters_ns="$(yq -r '.spec.defaultValues.apps[] | select(.name == "voters") | .namespace' "${apps}")"
    if [[ -n "${voters_ns}" ]]; then
        [[ "$(yq -r '.podAnnotationScrape.enabled // false' "${values}")" == "true" ]] ||
            fail "${apps}: otel-cluster's podAnnotationScrape isn't enabled, the voters app's metrics aren't scraped"
        NS="${voters_ns}" yq -e '.podAnnotationScrape.namespaces // [] | contains([strenv(NS)])' "${values}" \
            >/dev/null 2>&1 ||
            fail "${apps}: otel-cluster's podAnnotationScrape.namespaces doesn't have the voters app's ${voters_ns}"
    fi
    [[ "$(yq -r '.podAnnotationScrape.enabled // false' "${values}")" == "true" ]] || return 0
    if [[ ! -f "${dir}/chart.yaml" ]]; then
        fail "${apps}: otel-cluster wasn't rendered"
        return
    fi
    config="$(yq ea 'select(.kind == "ConfigMap") | .data["collector.yaml"] | select(. != null)' "${dir}/chart.yaml")"
    if [[ -z "${config}" ]]; then
        fail "${apps}: otel-cluster's rendered ConfigMap has no collector.yaml"
        return
    fi
    job="$(yq '.receivers["prometheus/victoriametrics"].config.scrape_configs[] | select(.job_name == "kubernetes-pods")' \
        <<<"${config}")"
    if [[ -z "${job}" ]]; then
        fail "${apps}: otel-cluster's prometheus/victoriametrics receiver has no kubernetes-pods job"
        return
    fi
    check "${apps}: the kubernetes-pods job's namespaces" "$(yq -o json -I0 '.podAnnotationScrape.namespaces' "${values}")" \
        "$(yq -o json -I0 '[.kubernetes_sd_configs[] | select(.role == "pod") | .namespaces.names[]]' <<<"${job}")"
    [[ "$(yq -r '.podAnnotationScrape.interval // ""' "${values}")" == "" ]] ||
        check "${apps}: the kubernetes-pods job's interval" "$(yq -r '.podAnnotationScrape.interval' "${values}")" \
            "$(yq -r '.scrape_interval' <<<"${job}")"
    check "${apps}: the kubernetes-pods job keeps pods annotated prometheus.io/scrape" "true" \
        "$(yq -r '[.relabel_configs[] | select(.action == "keep" and
            (.source_labels | join(",")) == "__meta_kubernetes_pod_annotation_prometheus_io_scrape")] | length > 0' <<<"${job}")"
    check "${apps}: prometheus/victoriametrics in the metrics/victoriametrics pipeline" "true" \
        "$(yq -r '.service.pipelines["metrics/victoriametrics"].receivers // [] | contains(["prometheus/victoriametrics"])' \
            <<<"${config}")"
}

checked=0
for apps in "${apps_files[@]}"; do
    cluster_dir="$(dirname "$(dirname "$(dirname "${apps}")")")"
    name="$(basename "${cluster_dir}")"
    mkdir -p "${work}/${name}/apps/inputs" "${work}/${name}/flux" "${work}/${name}-render"
    cp "${cluster_dir}/flux/cluster-config.yaml" "${work}/${name}/flux/"
    # bin/ci-apps.sh substitutes an app's infra with the tf-config too, e.g. the EKS cluster's voters, #405
    [[ ! -f "${cluster_dir}/flux/tf-config.yaml" ]] || cp "${cluster_dir}/flux/tf-config.yaml" "${work}/${name}/flux/"
    restored="${work}/${name}/apps/inputs/apps.yaml"
    if ! grep -q '^    apps: \[\]$' "${apps}" || ! grep -q '^#    apps:$' "${apps}"; then
        # Not commented out, bin/ci-apps.sh checks the apps themselves, only the grafana and otel apps' checks are left
        if [[ ${#policy_only[@]} -eq 0 ]] && [[ "$(yq -r '[.spec.defaultValues.apps[] |
            select(.name == "grafana" or .name == "otel")] | length' "${apps}")" != "0" ]]; then
            echo "=== ${apps}: the grafana and otel apps"
            cp "${apps}" "${restored}"
            if ! CI_APPS_REPO="${ROOT_DIR}" CI_APPS_WORK_DIR="${work}/${name}-render" "${ROOT_DIR}/bin/ci-apps.sh" "${restored}" > /dev/null; then
                fail "${apps}: bin/ci-apps.sh on the apps"
            fi
            grafana "${restored}" "${work}/${name}/flux/cluster-config.yaml" "${work}/${name}-render"
            rules "${restored}" "${work}/${name}-render"
            scrape "${restored}" "${work}/${name}-render"
        fi
        continue
    fi
    echo "=== ${apps}: the commented out apps, restored"
    awk '/^    apps: \[\]$/ {next} /^#    apps:$/ {on = 1} on && /^#/ {sub(/^#/, "")} {print}' "${apps}" > "${restored}"
    if ! yq '.spec.defaultValues.apps | length' "${restored}" >/dev/null; then
        fail "${apps}: the commented out apps aren't valid YAML once restored"
        continue
    fi
    yq -i "(.data.claudeMonAppId | select(. == \"\")) = \"${TEST_APP_ID}\" |
        (.data.claudeMonAppInstallId | select(. == \"\")) = \"${TEST_INSTALL_ID}\"" \
        "${work}/${name}/flux/cluster-config.yaml"
    checked=$((checked + 1))
    if ! CI_APPS_REPO="${ROOT_DIR}" CI_APPS_WORK_DIR="${work}/${name}-render" "${ROOT_DIR}/bin/ci-apps.sh" "${policy_only[@]}" "${restored}"; then
        fail "${apps}: bin/ci-apps.sh on the restored apps"
    fi
    if [[ ${#policy_only[@]} -eq 0 ]]; then
        grafana "${restored}" "${work}/${name}/flux/cluster-config.yaml" "${work}/${name}-render"
        rules "${restored}" "${work}/${name}-render"
        scrape "${restored}" "${work}/${name}-render"
    fi
done

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} check(s) failed" >&2
    exit 1
fi
echo "restored apps checks passed, ${checked} apps.yaml file(s) with commented out apps"
