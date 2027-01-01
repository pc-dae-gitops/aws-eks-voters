#!/usr/bin/env bash

# Checks the clusters' apps, <cluster>/apps/inputs/apps.yaml:
#  - Policy: only the CD runner scale sets, the cd-* apps, may have the write-scoped Docker Hub token, the
#    dockerhub-credentials secret. Only the cd-* apps and the Claude agent runner sets, the claude-* apps, may set
#    runner.buildkit.enabled, the rootless BuildKit sidecar, not the general runner sets, and every claude-* app's
#    arc-runners chart releases set it, so the agent can build images to check a change before it pushes, see the
#    comments in the clusters' apps.yaml. When rendered, a release with runner.buildkit.enabled has the buildkit
#    container. Every cd-* app's arc-runners chart releases set runner.priorityClass.create, so their pods are
#    scheduled ahead of the agent and CI runners' on a full node and merged releases are published,
#    pc-dae-gitops/mac-k8s#152. The general, CI, runner sets may set runner.priorityClass.create too, with a value
#    below every cd-* release's, so CI goes ahead of the agents but behind CD, issue #328. The Claude agent runner
#    sets, claude-*, don't set runner.priorityClass, so they keep the default, 0, and go last. No app sets
#    runner.priorityClass.name, whose value can't be checked, or preemptionPolicy PreemptLowerPriority, which would
#    evict running jobs. When rendered with a chart that declares runner.priorityClass, a release with create has its
#    PriorityClass and the runner pod its priorityClassName.
#  - Every arc-runners chart release sets runnerImage: the chart's default image, paulcarltondae/arc-runner:<tag>, isn't
#    always published, and is prefixed with the cluster-config's registry.
#  - No app's config or release values use the kind cluster's local registry, localhost[:<port>]/..., which only has the
#    images pushed to it by hand, it isn't a pull-through cache, and the pc-dae-voters/voters apps set votersRegistry,
#    as its manifests' default is localhost:5001, e.g. docker.io/paulcarltondae, where its CD pushes the images.
#  - <cluster>/flux/cluster-config.yaml's registry is empty, i.e. Docker Hub, or a registry host, e.g. registry.example.com
#    or localhost:5001, not a Docker Hub account: the arc-runners chart puts it in front of paulcarltondae/arc-runner.
#  - Every Claude agent runner set, an arc-runners chart release of a claude-* app, sets runner.resources' CPU and
#    memory requests and limits, as the agent builds and tests changes in the pod and the chart's default limits are 2
#    CPUs and 4Gi, and, when rendered, its runner container has those resources.
#  - Only kind clusters, kindCluster "true" in <cluster>/flux/cluster-config.yaml, may set runner.cache.enabled, the
#    arc-runners chart's persistent cache is a hostPath volume in kind's /var/local-path-provisioner, and not the CD
#    runner scale sets, the cd-* apps, as a scale set's jobs share its cache and those publish with credentials. When
#    rendered, a release with the cache has the cache hostPath volume, at
#    /var/local-path-provisioner/arc-runner-cache/<namespace>/<runner scale set name>, the cache-permissions init container
#    and GOMODCACHE in its runner container.
#  - Only the Claude agent runner sets, claude-* apps, on kind clusters may set targetReader.enabled, which mounts the
#    EKS target cluster's kubeconfig and its AWS account's read-only credentials: on the EKS cluster the agent reads it
#    in-cluster and gets the role through EKS Pod Identity, and no other runner set should have AWS credentials. It is
#    optional, the kind cluster's agents don't set it, #400, as its ExternalSecret never syncs while there is no EKS
#    cluster, and when there is the agents run on it. When
#    rendered, a release with targetReader has the claude-agent-target secret volume, mounted read only, and
#    AWS_SHARED_CREDENTIALS_FILE, AWS_CONFIG_FILE and TARGET_KUBECONFIG in its runner container, and no AWS key in its
#    environment.
#  - Every Claude agent runner set, a claude-* app's arc-runners chart release, has the agent's read-only Grafana and
#    target access: the claude-grafana-viewer-token secret in runner.envFromSecrets, read from Vault with
#    { external: true } at the path the cluster's grafana app's serviceAccountTokens pushes a Viewer token to, a
#    { pushed: true } secret of that app, so nobody makes the token by hand, #330, and, when an app has a
#    { pushed: true } secret, when rendered or with MAC_K8S_DIR set, mac-k8s's deploy-apps.sh and apps ResourceSet know
#    the marker, pc-dae-gitops/mac-k8s#179,
#    CLAUDE_AGENT_GRAFANA_URL in runner.extraEnv, and with an https URL customCA.enabled and
#    CLAUDE_AGENT_GRAFANA_CA_FILE, as the ingresses' certificates are from the local CA. On a cluster that isn't kind
#    AWS_REGION, as EKS Pod Identity doesn't set it, and its
#    namespace in the EKS config's claude_agent_namespaces, EKS_CONFIG, default local-cluster/flux/eks-config.yaml, which
#    names no other namespace. When rendered, its runner container has CLAUDE_AGENT_GRAFANA_URL, the secret in its
#    envFrom, and a mount at CLAUDE_AGENT_GRAFANA_CA_FILE.
#  - The Claude orchestration server and session store, the claude-orchestrator app, see pc-dae-gitops/mac-k8s's
#    images/claude-orchestrator/README.md: at most one in a cluster, and a server only manages the repositories whose
#    RUNNER_PREFIX Actions variable names its cluster, as the runners do, so the kind and EKS clusters' servers never
#    both nudge and merge: its config.runnerPrefix is local on a kind cluster, kindCluster "true", and on another the
#    prefix every claude-* runnerScaleSetName starts with, e.g. aws, not local. On a kind cluster its
#    config.contextBundle.cluster is a variable, e.g. ${clusterName}, so its alert context bundles hold the cluster
#    sections, issue #516. When rendered, or with MAC_K8S_DIR set,
#    mac-k8s's chart declares config.runnerPrefix, a server without it would manage every repository, pc-dae-gitops/mac-k8s#120.
#    Its config.dryRun, when set, is a YAML boolean, true or false, not a string such as "false", whose meaning to the
#    server isn't what it reads as. So are its config.actions.enabled and config.actions.dryRun, the recovery actions
#    API, issue #230. With config.actions.enabled, admissionPolicy.enabled isn't turned off, an app's own
#    config.actions.deniedNamespaces still names kube-system, flux-system, vault, external-secrets and kyverno, and,
#    when rendered or with MAC_K8S_DIR set, mac-k8s's chart declares config.actions, pc-dae-gitops/mac-k8s#136.
#    Its claude-orchestrator-github-app secret's github_app_id and github_app_private_key are
#    environment variables, e.g. ${GITHUB_CLAUDE_ORCHESTRATOR_APP_ID}, each of its config.repositories' namespaces is a
#    claude-* app's, the Claude agent runner sets', each repository's selfPaths, after whose merge the server checks
#    its own rollout, pc-dae-gitops/mac-k8s#253, is a list of non-empty relative paths, on a kind cluster mac-k8s's
#    entry lists images/claude-orchestrator/, issue #550, and on a cluster with it every claude-* app's arc-runners chart
#    release sets sessionStore.enabled, its namespace is in config.repositories, whose namespaces the server's
#    NetworkPolicy lets reach it, and sessionStore.url is the server's Service,
#    http://claude-orchestrator.<its namespace>.svc:8080. A cluster without it has no sessionStore.enabled release. When
#    rendered, a release with sessionStore.enabled has CLAUDE_AGENT_SESSION_STORE_URL, its URL, in its runner container,
#    and its projected token mounted at sessionStore.mountPath, default /var/run/secrets/claude-session-store.
#  - The claude-orchestrator's daily review, issue #483: its newRelicApiKeySecret names one of the app's secrets, whose
#    key is a ${...} reference, never the key itself. config.dailyReview.enabled, when set, is a boolean, and when true
#    only on a kind cluster, with repo one of config.repositories, and with a New Relic accountId, digits, a US
#    or EU region, a cluster and newRelicApiKeySecret.
#  - On a cluster that isn't kind, kindCluster not "true", every arc-runners chart release sets listener.resources'
#    CPU and memory requests, the CPU no more than 100m: the listener idles on a long poll, about 1m CPU, and the
#    chart's default requests, 500m and 1Gi, reserved so much of the EKS cluster's CPU that its CD runners couldn't be
#    scheduled. When rendered, the listener container has those requests, and requests no more than 100m CPU.
#  - On any cluster, every arc-runners chart release sets runner.env.printLogToStdout "0" or "false": the chart's
#    default, "1", prints the runner's diagnostic log to stdout, about 20,000 lines a job, which Loki ingests, and Loki
#    takes its INFO lines that contain "error" as errors, so every job longer than about 5 minutes fired
#    KubePodLogErrors for its runner pod, on the EKS cluster, #118, and on the kind cluster, #295. When rendered, the runner container's ACTIONS_RUNNER_PRINT_LOG_TO_STDOUT is
#    that value.
#  - On a cluster that isn't kind, every arc-runners chart release with runner.buildkit.enabled sets
#    runner.buildkit.resources.limits.cpu, no more than 2 CPUs: the chart's default, 4, is a whole t3.xlarge node, and a
#    CD build held its node at 100% CPU, starving the pods beside it. When rendered, the buildkit container's CPU limit is
#    no more than 2 CPUs.
#  - On a cluster that isn't kind, every pc-dae/observability loki chart release, chart ./loki/loki, in mode distributed
#    sets scaling.distributed.<component>.resources' CPU and memory requests for each of its components, ingester,
#    distributor, querier, queryFrontend, queryScheduler, indexGateway, compactor, patternIngester and gateway: the
#    chart's are none, and the BestEffort pods got almost no CPU when a runner filled their node, so the ingesters
#    missed the distributors' stream rate requests. When rendered, each component's workload, labelled
#    app.kubernetes.io/component=<component in kebab case>, has those requests in its first container. The
#    patternIngester requests at least 250m CPU and 2Gi: it mines patterns from every log line in bursts of about a CPU
#    and holds hours of them, and at 50m the distributors' pushes to it timed out and they logged an error for each.
#  - Every loki chart release, on any cluster and in either mode, sets loki.loki.limits_config's ingestion_rate_mb and
#    ingestion_burst_size_mb above Loki's defaults, 4 and 6: at 4MB/s for the cluster, 2MB/s for each of two
#    distributors, bursts of the OTel gateway's batches were rejected and the distributors logged an error for each, and
#    on the kind cluster the gateway's replay of its queues after a restart was rejected, and it held the retries in
#    memory until it refused new data. When rendered, the Loki config, the loki ConfigMap's config.yaml, has those
#    limits.
#  - On a cluster that isn't kind, every distributed loki chart release sets loki.loki.pattern_ingester's
#    connection_timeout and client_config.remote_timeout above Loki's defaults, 2s and 5s, unless it disables the
#    pattern ingester: pushes of a batch of logs to a pattern ingester on a busy node took over 2s, and the distributors
#    logged an error for each. When rendered, the Loki config has those timeouts.
#  - On a kind cluster, every monolithic loki chart release sets loki.loki.pattern_ingester.enabled to false: the
#    patterns it mines from every log line held most of Loki's heap, at Loki's defaults 1.6GB of 2GB, issues #200 and
#    #260, and still 57% of it with a 1h retain_for and 15m max_chunk_age, which fired KubeContainerMemoryHigh, issues
#    #273 and #291. When rendered, the Loki config has pattern_ingester.enabled false.
#  - On a kind cluster, every pc-dae/observability mimir chart release, chart ./mimir/mimir, sets mode monolithic, one
#    Mimir process, as the distributed Mimir, with MinIO and Kafka, doesn't fit on the Mac, and no app releases the
#    victoria-metrics chart, ./victoria-metrics/victoria-metrics, or is called victoria-metrics: the kind cluster's
#    metrics store is Mimir, issue #251. When rendered, a monolithic mimir release has the StatefulSet mimir and the
#    Service mimir-gateway, and no HelmRelease of the upstream mimir-distributed chart, which is what an observability
#    main older than the mimir chart's 0.2.0 renders, as it ignores mode. Every monolithic one also sets
#    monolithic.storage.storageClass to MIMIR_KIND_STORAGE_CLASS, local-node, mac-k8s's kind storage class on the
#    node's own disk: Mimir's filesystem bucket stores a checksum in each file's user.* extended attribute, which the
#    Mac's file sharing under standard and hostpath doesn't support, so no block was ever shipped, issue #290. When
#    rendered, the mimir StatefulSet's data volume claim has the release's storageClass. Every monolithic one also sets
#    monolithic.storage.persistentVolumeClaimRetentionPolicy.whenDeleted: Delete, so deleting the StatefulSet with the
#    orchestrator's cluster-action, which refuses PVCs, deletes its volume too, e.g. to move it to another storage
#    class, which a claim template can't change, issue #290. When rendered, the StatefulSet has the release's
#    persistentVolumeClaimRetentionPolicy, which needs the observability mimir chart 0.3.0 or later.
#  - On a kind cluster, every pc-dae/observability grafana chart release, chart ./grafana/grafana, sets
#    grafana.persistence.enabled true: without it Grafana's database, which holds its alert state, is on an emptyDir,
#    so each restart of the Grafana pod forgets the alerts that were firing, never sends their resolved notifications,
#    and the alert workflow never closes their issues, issue #268.
#  - Every pc-dae/observability otel gateway chart release, chart ./otel/gateway/collector, that sets
#    goMemLimitPercentage or memoryLimiter keeps GOMEMLIMIT at or below the memory_limiter's soft limit,
#    goMemLimitPercentage, 0 for none, no more than memoryLimiter.limitPercentage - spikeLimitPercentage, the chart's
#    defaults 80, 75 and 15: above it the Go GC doesn't work until the limiter is already refusing data, and the kind
#    cluster's gateway refused most of its data for days, aws-eks-voters#158. When rendered, the gateway StatefulSet's
#    GOMEMLIMIT is goMemLimitPercentage of its memory limit, and the gateway-collector ConfigMap's memory_limiter has
#    the release's percentages. goMemLimitPercentage is also at least OTEL_GATEWAY_ALERT_HEADROOM points below
#    Grafana's KubeContainerMemoryHigh threshold, OTEL_GATEWAY_ALERT_PERCENT of the memory limit: the Go GC lets the
#    heap grow to GOMEMLIMIT, and the working set is the heap and more, so with GOMEMLIMIT at the threshold the kind
#    cluster's gateway sat at it and the alert fired whenever it had a backlog, aws-eks-voters#244.
#  - Every monolithic pc-dae/observability mimir chart release, chart ./mimir/mimir with mode monolithic, keeps
#    GOMEMLIMIT, monolithic.goMemLimitPercentage, the chart's default 85, 0 for none, at least
#    OTEL_GATEWAY_ALERT_HEADROOM points below KubeContainerMemoryHigh's threshold, for the same reason: with the
#    chart's 85% the kind cluster's Mimir's working set sat above the threshold, aws-eks-voters#281. Its GOMEMLIMIT is
#    also at least MIMIR_ALERT_HEADROOM_MIB below the threshold, of monolithic.resources.limits.memory, the chart's 2Gi
#    by default, for the page cache its working set also holds, aws-eks-voters#368. When rendered, the mimir
#    StatefulSet's GOMEMLIMIT is goMemLimitPercentage of its memory limit.
#  - Every pc-dae/observability tempo chart release, chart ./tempo/tempo, keeps GOMEMLIMIT, goMemLimitPercentage, the
#    chart's default 85, 0 for none, at least OTEL_GATEWAY_ALERT_HEADROOM points below KubeContainerMemoryHigh's
#    threshold, as for Mimir. When rendered, the upstream chart's tempo StatefulSet's GOMEMLIMIT is goMemLimitPercentage
#    of its memory limit.
#  - A pc-dae-voters/voters app's config.votersTracing is the string "true" or "false", the voters manifests read it
#    from the app's config ConfigMap, app-vars-<app>, and with "true" its traces have somewhere to go, issue #321: its
#    votersOtelEndpoint, by default http://gateway-collector.otel.svc:4318, is in the namespace of an app with an otel
#    gateway chart release, an app has a tempo chart release, every otel gateway chart release sets
#    targets.tempo.enabled true and every grafana chart release datasources.tempo.enabled true, and their
#    targets.tempo.endpoint and datasources.tempo.url, by default the tempo Service in tempo, are in a tempo app's
#    namespace.
#  - Every otel gateway chart release that turns on the pprof extension, pprof.enabled, keeps its endpoint on the
#    loopback interface, localhost or 127.0.0.1 with a port, the chart's default localhost:1777: its profiles aren't
#    authenticated, aws-eks-voters#235. When rendered, the gateway-collector ConfigMap's pprof extension has that
#    endpoint.
#  - Every arc-runners chart release, chart ./local-cluster/apps/arc-runners/chart: its values, with the ${...}
#    variables substituted as Flux does, from <cluster>/flux/cluster-config.yaml, the app's config and nameSpace, are
#    rendered with helm template against pc-dae-gitops/mac-k8s's chart, then the values the chart passes the upstream
#    gha-runner-scale-set chart are rendered with it, and everything, including the runner pod, is validated with
#    kubeconform against the Kubernetes and CRD schemas. A variable with no value and no default fails the check.
#  - Every other chart release of an app whose source is another repository, e.g. the otel, victoria-metrics, loki and
#    grafana apps' pc-dae/observability charts: its values, substituted in the same way, with the cluster-config's
#    clusterType as the HelmRelease passes it, are rendered with helm template against the app's source repository, at
#    its sourceBranch, then each upstream chart the release's HelmReleases install from a HelmRepository is rendered with
#    the HelmRelease's values, and everything is validated with kubeconform. A URL in the values to a service in the
#    cluster, http://<service>.<namespace>.svc..., must be in the namespace of one of the cluster's apps.
#  - Every other chart release of an app with no sourceGitHubRepo, whose GitRepository is mac-k8s's main, the apps
#    ResourceSet's default source, e.g. the claude-orchestrator, consul and arc-controller apps: rendered in the same
#    way against the mac-k8s clone, MAC_K8S_REF or MAC_K8S_DIR, and the chart must exist there.
#  - An app's deploy settings, the pre-deploy and post-deploy scripts mac-k8s's deploy-apps.sh runs, with Vault's root
#    token, before and after it configures the app, pc-dae-gitops/mac-k8s#207: deploy is a map with only preScript and
#    postScript, each a path relative to this repository's top level folder, under bin/apps/, so bin/ci-changes.sh
#    runs these checks when one changes, without .. segments or whitespace, to a file tracked by git, with mode 100755,
#    that passes shellcheck. When rendered, or with MAC_K8S_DIR set, mac-k8s's deploy-apps.sh knows deploy.preScript.
# Needs helm, yq, jq, python3 and git, installs kubeconform with bin/ci-tools.sh. Clones mac-k8s at MAC_K8S_REF, default
# main, unless MAC_K8S_DIR is set to a clone, and the apps' source repositories, which must be public, unless
# SOURCE_REPOS_DIR is set to a folder with clones at <org>/<repository>/<branch>. CI_APPS_WORK_DIR, when set, keeps the
# rendered charts there, in <app>-<release>/. CI_APPS_REPO, when set, is the repository whose deploy scripts an apps.yaml
# outside a git repository names, e.g. a copy of a cluster's.
# Usage: bin/ci-apps.sh [--policy-only] [<apps.yaml>...]
#   Default: local-cluster/apps/inputs/apps.yaml and target-cluster/apps/inputs/apps.yaml. --policy-only skips the
#   rendering, it needs no network.
# Version: 1.28

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
ARC_RUNNERS_CHART="./local-cluster/apps/arc-runners/chart"
KUBERNETES_VERSION="${KUBERNETES_VERSION:-1.37.0}"
CRD_SCHEMAS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
MAC_K8S_REPO="${MAC_K8S_REPO:-https://github.com/pc-dae-gitops/mac-k8s.git}"
MAC_K8S_REF="${MAC_K8S_REF:-main}"
ORCHESTRATOR_APP="claude-orchestrator"
ORCHESTRATOR_PORT=8080
# The namespaces the claude-orchestrator's recovery actions must never touch, issue #230: an app that sets its own
# config.actions.deniedNamespaces, which replaces mac-k8s's chart's list, must still name them
ORCHESTRATOR_DENIED_NAMESPACES=(kube-system flux-system vault external-secrets kyverno)
SESSION_STORE_MOUNT_PATH="/var/run/secrets/claude-session-store"
LISTENER_MAX_CPU_MILLICORES=100
BUILDKIT_MAX_CPU_MILLICORES=2000
LOKI_CHART="./loki/loki"
MIMIR_CHART="./mimir/mimir"
VICTORIA_METRICS_CHART="./victoria-metrics/victoria-metrics"
GRAFANA_CHART="./grafana/grafana"
# The observability repository's New Relic Kubernetes agent chart, and the namespaces whose logs it must send, #405
NR_AGENT_CHART="./newrelic/nr-agent"
NR_AGENT_LOG_NAMESPACES="kube-system local-path-storage flux-system cert-manager external-secrets kyverno reloader traefik vault consul arc-* cd-* claude-*"
OTEL_GATEWAY_CHART="./otel/gateway/collector"
# The otel gateway chart's defaults, goMemLimitPercentage, memoryLimiter.limitPercentage and spikeLimitPercentage
OTEL_GATEWAY_DEFAULTS=(80 75 15)
# The otel gateway chart's default pprof.endpoint
OTEL_GATEWAY_PPROF_ENDPOINT="localhost:1777"
# The observability grafana chart's alerting.rules.resources.containerMemory.percent, KubeContainerMemoryHigh, and
# how far below it a tuned gateway's GOMEMLIMIT must be, for what the working set holds besides the Go heap
OTEL_GATEWAY_ALERT_PERCENT=70
OTEL_GATEWAY_ALERT_HEADROOM=5
# The storage class a kind cluster's monolithic Mimir's volume must use, mac-k8s's, on the node's own disk, whose files
# support extended attributes, issue #290
MIMIR_KIND_STORAGE_CLASS="local-node"
# The observability mimir chart's default monolithic.goMemLimitPercentage and memory limit
MIMIR_GOMEMLIMIT_DEFAULT=85
MIMIR_MEMORY_LIMIT_DEFAULT="2Gi"
# How far below KubeContainerMemoryHigh's threshold, in MiB, a monolithic Mimir's GOMEMLIMIT must be: its working set
# is its Go memory, up to GOMEMLIMIT, and the page cache of the blocks, WAL and chunks it reads and writes, which was up
# to about 450Mi on the kind cluster, so at 2Gi with GOMEMLIMIT 1228MiB, 206MiB below the threshold, it fired, #368
MIMIR_ALERT_HEADROOM_MIB=512
TEMPO_CHART="./tempo/tempo"
# The observability tempo chart's default goMemLimitPercentage
TEMPO_GOMEMLIMIT_DEFAULT=85
# The defaults of the voters manifests' votersOtelEndpoint, the otel gateway chart's targets.tempo.endpoint and the
# grafana chart's datasources.tempo.url
VOTERS_OTEL_ENDPOINT_DEFAULT="http://gateway-collector.otel.svc:4318"
OTEL_GATEWAY_TEMPO_ENDPOINT_DEFAULT="http://tempo.tempo.svc:4318"
GRAFANA_TEMPO_URL_DEFAULT="http://tempo.tempo.svc:3200"
LOKI_COMPONENTS=(ingester distributor querier queryFrontend queryScheduler indexGateway compactor patternIngester
    gateway)
# Minimum requests, <component>:<millicores>:<Mi>, for a distributed Loki's components on a cluster that isn't kind
LOKI_MIN_REQUESTS=(patternIngester:250:2048)
# Loki's default ingestion limits, every Loki must set higher ones
LOKI_LIMITS=(ingestion_rate_mb:4 ingestion_burst_size_mb:6)
# Loki's default pattern ingester timeouts in seconds, under loki.pattern_ingester, a distributed Loki on a cluster that
# isn't kind must set longer ones
LOKI_PATTERN_TIMEOUTS=(connection_timeout:2 client_config.remote_timeout:5)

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

# CI_APPS_WORK_DIR keeps the rendered output, in <app>-<release>/, e.g. for bin/ci-apps-restored.sh's checks
if [[ -n "${CI_APPS_WORK_DIR:-}" ]]; then
    work="${CI_APPS_WORK_DIR}"
    mkdir -p "${work}"
else
    work="$(mktemp -d)"
    trap 'rm -rf "${work}"' EXIT
fi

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

# policy <apps.yaml>: the apps, other than cd-*, that have the Docker Hub credentials, the apps, other than cd-* and
# claude-*, that set BuildKit, the claude-* apps' arc-runners releases that don't set runner.resources, and the
# observability grafana releases that don't turn on alerting.github and alerting.rules
function policy() {
    local apps="$1" offenders
    offenders="$(yq -r '
        .spec.defaultValues.apps // [] | .[] | select(.name | test("^cd-") | not) |
        select(
            ((.secrets // {}) | has("dockerhub-credentials")) or
            ([.releases // [] | .[] | .values.runner.envFromSecrets // [] | .[] | select(. == "dockerhub-credentials")] | length > 0)
        ) | .name' "${apps}")"
    local app
    while read -r app; do
        [[ -n "${app}" ]] || continue
        fail "${apps}: ${app} isn't a cd-* app but has the dockerhub-credentials secret"
    done <<<"${offenders}"

    offenders="$(yq -r '
        .spec.defaultValues.apps // [] | .[] | select(.name | test("^(cd|claude)-") | not) |
        select([.releases // [] | .[] | select(.values.runner.buildkit.enabled == true)] | length > 0) |
        .name' "${apps}")"
    while read -r app; do
        [[ -n "${app}" ]] || continue
        fail "${apps}: ${app} sets runner.buildkit.enabled, only the cd-* and claude-* apps may build images"
    done <<<"${offenders}"

    # shellcheck disable=SC2016 # $app is a yq variable
    offenders="$(CHART="${ARC_RUNNERS_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | select(.name | test("^claude-")) | . as $app | .releases // [] | .[] |
        select(.chart == strenv(CHART) and .values.runner.buildkit.enabled != true) |
        $app.name + ", release " + .name' "${apps}")"
    while read -r app; do
        [[ -n "${app}" ]] || continue
        fail "${apps}: ${app} doesn't set runner.buildkit.enabled, the Claude agent builds images to check its changes"
    done <<<"${offenders}"

    offenders="$(yq -r '
        .spec.defaultValues.apps // [] | .[] | select(.name | test("^claude-")) |
        select([.releases // [] | .[] | select(.values.runner | has("priorityClass"))] | length > 0) |
        .name' "${apps}")"
    while read -r app; do
        [[ -n "${app}" ]] || continue
        fail "${apps}: ${app} sets runner.priorityClass, the Claude agent runners go behind the CD and CI runners," \
            "issue #328"
    done <<<"${offenders}"

    # shellcheck disable=SC2016 # $app is a yq variable
    offenders="$(yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select(.values.runner.priorityClass != null) |
        select((.values.runner.priorityClass | has("name")) or
            .values.runner.priorityClass.preemptionPolicy == "PreemptLowerPriority") |
        $app.name + ", release " + .name' "${apps}")"
    while read -r app; do
        [[ -n "${app}" ]] || continue
        fail "${apps}: ${app} sets runner.priorityClass.name or preemptionPolicy PreemptLowerPriority, runners only" \
            "go ahead in the queue with their own PriorityClass, they never evict a running job, pc-dae-gitops/mac-k8s#152"
    done <<<"${offenders}"

    # The chart's default priorityClass.value is 1000, a CI runner set's must be below every CD runner set's
    # shellcheck disable=SC2016 # $app is a yq variable
    offenders="$(yq -r '
        [.spec.defaultValues.apps // [] | .[] | select(.name | test("^cd-")) | .releases // [] | .[] |
            .values.runner.priorityClass.value // 1000] as $cd | ($cd | min // 1000) as $lowest |
        .spec.defaultValues.apps // [] | .[] | select(.name | test("^(cd|claude)-") | not) | . as $app |
        .releases // [] | .[] | select(.values.runner.priorityClass != null) |
        select((.values.runner.priorityClass.value // 1000) >= $lowest) |
        $app.name + ", release " + .name + ", " + ((.values.runner.priorityClass.value // 1000) | tostring) +
            " not below " + ($lowest | tostring)' "${apps}")"
    while read -r app; do
        [[ -n "${app}" ]] || continue
        fail "${apps}: ${app}: a CI runner set's runner.priorityClass.value must be below every cd-* app's, so CD" \
            "goes first, issue #328"
    done <<<"${offenders}"

    # shellcheck disable=SC2016 # $app is a yq variable
    offenders="$(CHART="${ARC_RUNNERS_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | select(.name | test("^cd-")) | . as $app | .releases // [] | .[] |
        select(.chart == strenv(CHART) and .values.runner.priorityClass.create != true) |
        $app.name + ", release " + .name' "${apps}")"
    while read -r app; do
        [[ -n "${app}" ]] || continue
        fail "${apps}: ${app} doesn't set runner.priorityClass.create, the CD runners must be scheduled ahead of the" \
            "agent and CI runners, pc-dae-gitops/mac-k8s#152"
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

    # shellcheck disable=SC2016 # $app is a yq variable
    offenders="$(yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | [.config, .releases] | .. |
        select(tag == "!!str" and test("^localhost(:[0-9]+)?(/|$)")) | $app.name + ": " + .' "${apps}")"
    while read -r app; do
        [[ -n "${app}" ]] || continue
        fail "${apps}: ${app}, the kind cluster's local registry isn't a cache, it only has the images pushed to it," \
            "use the registry the images are published to, e.g. docker.io/paulcarltondae"
    done <<<"${offenders}"

    offenders="$(yq -r '
        .spec.defaultValues.apps // [] | .[] |
        select(.source.sourceGitHubOrg == "pc-dae-voters" and .source.sourceGitHubRepo == "voters") |
        select((.config.votersRegistry // "") == "") | .name' "${apps}")"
    while read -r app; do
        [[ -n "${app}" ]] || continue
        fail "${apps}: ${app} doesn't set votersRegistry, the voters manifests' default is the kind cluster's local" \
            "registry, localhost:5001"
    done <<<"${offenders}"

    # shellcheck disable=SC2016 # $app is a yq variable
    offenders="$(CHART="${ARC_RUNNERS_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | select(.name | test("^claude-")) | . as $app | .releases // [] | .[] |
        select(.chart == strenv(CHART)) |
        select((.values.runner.resources.requests.cpu // "") == "" or (.values.runner.resources.requests.memory // "") == "" or
            (.values.runner.resources.limits.cpu // "") == "" or (.values.runner.resources.limits.memory // "") == "") |
        $app.name + ", release " + .name' "${apps}")"
    while read -r app; do
        [[ -n "${app}" ]] || continue
        fail "${apps}: ${app} doesn't set runner.resources' cpu and memory requests and limits, the chart's default" \
            "limits, 2 CPUs and 4Gi, are too small for the Claude agent's builds"
    done <<<"${offenders}"

    # Every cluster's Grafana, the observability repository's ./grafana/grafana chart, sends its alerts here, so a
    # Kubernetes or Flux problem on either cluster raises an alert issue, see the README's Alerts, aws-eks-voters#156
    # shellcheck disable=SC2016 # $app is a yq variable
    offenders="$(yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select((.chart // "") | sub("/$"; "") | test("(^|/)grafana/grafana$")) |
        select((.values.alerting.github.enabled // false) != true or (.values.alerting.rules.enabled // false) != true) |
        $app.name + ", release " + .name' "${apps}")"
    while read -r app; do
        [[ -n "${app}" ]] || continue
        fail "${apps}: ${app} doesn't turn on both alerting.github.enabled and alerting.rules.enabled, so the" \
            "cluster's alerts wouldn't raise issues on this repository"
    done <<<"${offenders}"
}

# cache <apps.yaml> <cluster-config.yaml>: the apps that set runner.cache.enabled, a hostPath volume for kind, on a
# cluster that isn't kind, or that are cd-* apps, which publish with credentials
function cache() {
    local apps="$1" kind offenders app
    kind="$(yq -r '.data.kindCluster // "false"' "$2")"
    offenders="$(KIND="${kind}" yq -r '
        .spec.defaultValues.apps // [] | .[] |
        select(([.releases // [] | .[] | select(.values.runner.cache.enabled == true)] | length) > 0) |
        select((.name | test("^cd-")) or (strenv(KIND) != "true")) | .name' "${apps}")"
    while read -r app; do
        [[ -n "${app}" ]] || continue
        if [[ "${app}" == cd-* ]]; then
            fail "${apps}: ${app} sets runner.cache.enabled, a cd-* app's jobs publish with credentials and would share" \
                "the cache"
        else
            fail "${apps}: ${app} sets runner.cache.enabled, but $2 isn't a kind cluster's, kindCluster \"true\"," \
                "the cache is a hostPath volume for kind"
        fi
    done <<<"${offenders}"
}

# target_reader <apps.yaml> <cluster-config.yaml>: the apps that set targetReader.enabled but aren't claude-* apps, or
# are on a cluster that isn't kind
function target_reader() {
    local apps="$1" kind offenders app
    kind="$(yq -r '.data.kindCluster // "false"' "$2")"
    offenders="$(KIND="${kind}" yq -r '
        .spec.defaultValues.apps // [] | .[] |
        select(([.releases // [] | .[] | select(.values.targetReader.enabled == true)] | length) > 0) |
        select((.name | test("^claude-") | not) or (strenv(KIND) != "true")) | .name' "${apps}")"
    while read -r app; do
        [[ -n "${app}" ]] || continue
        if [[ "${app}" != claude-* ]]; then
            fail "${apps}: ${app} sets targetReader.enabled, only the Claude agent's claude-* apps may have the target's" \
                "AWS credentials"
        else
            fail "${apps}: ${app} sets targetReader.enabled, but $2 isn't a kind cluster's, kindCluster \"true\"," \
                "on the EKS cluster the agent reads it in-cluster"
        fi
    done <<<"${offenders}"
}

# claude_access <apps.yaml> <cluster-config.yaml>: every Claude agent runner set, an arc-runners chart release of a
# claude-* app, has Grafana and the target's read-only access, see the claude-* apps' comments in the apps.yaml files:
# the claude-grafana-viewer-token secret in runner.envFromSecrets, read from Vault with { external: true } at the
# remoteKey of a grafana chart release's serviceAccountTokens account in the same cluster, which makes the token, a
# Viewer account with secretName claude-grafana-viewer-token and secretKey GRAFANA_SERVICE_ACCOUNT_TOKEN, whose remoteKey
# is apps/<grafana app>/<secret> and that app's secret is { pushed: true }, the one path mac-k8s's deploy-apps.sh lets it
# write, #330, and CLAUDE_AGENT_GRAFANA_URL, an http(s) URL, in runner.extraEnv; with an https URL, customCA.enabled and
# CLAUDE_AGENT_GRAFANA_CA_FILE, as the ingresses' certificates are from the local CA. On a kind cluster, a Grafana URL that isn't the target cluster's, under targetDnsSuffix: the kind cluster's
# agents triage its own Grafana's alerts, and the target may not exist, #283, and when it is the cluster's own ingress,
# under dnsSuffix, a runner.hostAliases entry for its host with an IP, as the ingress domain resolves to the Mac's
# loopback in the cluster's pods. On a cluster that isn't kind, AWS_REGION in runner.extraEnv, as EKS Pod Identity
# doesn't set it, and its namespace in the EKS config's claude_agent_namespaces, EKS_CONFIG, default
# local-cluster/flux/eks-config.yaml
# beside the cluster's folder, when it exists, which names no namespace without a claude-* app. The Grafana settings are
# only checked when the cluster has a grafana app; without one, since New Relic replaced it, #405, an agent with any of
# them fails, and claude_newrelic requires every agent's New Relic access
function claude_access() {
    local apps="$1" kind eks_config namespaces release namespace secret env_from url ca_file custom_ca
    local region ns target_dns dns aliases host pushed has_grafana
    # The Vault paths the cluster's Grafana pushes a Claude agent Viewer token to, one per line
    # shellcheck disable=SC2016 # $app and $values are yq variables
    pushed="$(CHART="${GRAFANA_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] | select(.chart == strenv(CHART)) |
        .values.serviceAccountTokens // {} | select((.enabled // false | tostring) == "true") | .accounts // [] | .[] |
        select(.secretName == "claude-grafana-viewer-token" and .secretKey == "GRAFANA_SERVICE_ACCOUNT_TOKEN" and
            .role == "Viewer") | .remoteKey // "" | tostring | select(test("^apps/[^/]+/[^/]+$")) |
        (split("/") | .[2]) as $secret | select((split("/") | .[1]) == $app.name and
            ($app.secrets // {} | .[$secret].pushed // false | tostring) == "true")' "${apps}")"
    kind="$(yq -r '.data.kindCluster // "false"' "$2")"
    target_dns="$(yq -r '.data.targetDnsSuffix // ""' "$2")"
    dns="$(yq -r '.data.dnsSuffix // ""' "$2")"
    eks_config="${EKS_CONFIG:-$(dirname "$(dirname "$(dirname "$(dirname "$(dirname "${apps}")")")")")/local-cluster/flux/eks-config.yaml}"
    namespaces=""
    if [[ "${kind}" != "true" && -f "${eks_config}" ]]; then
        namespaces="$(yq -r '.data.claude_agent_namespaces // ""' "${eks_config}" | tr ',' '\n' | sed 's/^ *//; s/ *$//')"
    fi
    # shellcheck disable=SC2016 # $app, $env and $values are yq variables
    # Unit separated, as a tab IFS would merge the empty fields
    has_grafana="$(CHART="${GRAFANA_CHART}" yq -r '[.spec.defaultValues.apps // [] | .[] | .releases // [] | .[] |
        select(.chart == strenv(CHART))] | length > 0' "${apps}")"
    while IFS=$'\037' read -r release namespace secret env_from url ca_file custom_ca region aliases; do
        [[ -n "${release}" ]] || continue
        if [[ "${has_grafana}" != "true" ]]; then
            # No Grafana in the cluster since #405, New Relic replaced it: no agent is left with Grafana settings that
            # point at nothing, an ExternalSecret that never syncs or an MCP server that can't connect
            [[ -z "${secret}" && "${env_from}" != "true" && -z "${url}" && -z "${ca_file}" ]] ||
                fail "${apps}: ${release} has Grafana settings, claude-grafana-viewer-token or CLAUDE_AGENT_GRAFANA_*," \
                    "but the cluster has no grafana app, remove them"
        elif [[ -z "${secret}" ]]; then
            fail "${apps}: ${release} has no claude-grafana-viewer-token secret read from Vault with { external: true }," \
                "e.g. apps/grafana/claude-grafana-viewer-token: { external: true }, the agent's Grafana MCP server needs it"
        elif ! grep -qxF "${secret}" <<<"${pushed}"; then
            fail "${apps}: ${release} reads its Grafana token from Vault at ${secret}, which no grafana chart release in" \
                "${apps} pushes: give the grafana app the secret { pushed: true } and a serviceAccountTokens account," \
                "role Viewer, secretName claude-grafana-viewer-token, secretKey GRAFANA_SERVICE_ACCOUNT_TOKEN, with" \
                "remoteKey ${secret}, apps/<grafana app>/<pushed secret>"
        fi
        [[ "${has_grafana}" != "true" || "${env_from}" == "true" ]] ||
            fail "${apps}: ${release} doesn't have claude-grafana-viewer-token in runner.envFromSecrets"
        if [[ "${has_grafana}" != "true" ]]; then
            :
        elif [[ ! "${url}" =~ ^https?://[^[:space:]/]+ ]]; then
            fail "${apps}: ${release} doesn't set CLAUDE_AGENT_GRAFANA_URL in runner.extraEnv to an http(s) URL, the" \
                "agent has no Grafana"
        elif [[ "${url}" == https://* && ("${custom_ca}" != "true" || -z "${ca_file}") ]]; then
            fail "${apps}: ${release} uses Grafana's ingress, ${url}, without customCA.enabled and" \
                "CLAUDE_AGENT_GRAFANA_CA_FILE, its certificate is from the local CA, which the runner image doesn't trust"
        fi
        if [[ "${kind}" == "true" && -z "${url}" ]]; then
            :
        elif [[ "${kind}" == "true" ]]; then
            # shellcheck disable=SC2016 # Flux's variable, substituted by deploy-apps.sh, not the shell
            if [[ "${url}" == *'${targetDnsSuffix'* || (-n "${target_dns}" && "${url}" == *"${target_dns}"*) ]]; then
                fail "${apps}: ${release}'s CLAUDE_AGENT_GRAFANA_URL, ${url}, is the target cluster's Grafana, use this" \
                    "cluster's, e.g. https://grafana.\${dnsSuffix}: its alerts are this cluster's, and the target may not" \
                    "exist"
            fi
            host="${url#*://}"
            host="${host%%[/:]*}"
            # shellcheck disable=SC2016 # Flux's variable, substituted by deploy-apps.sh, not the shell
            if [[ "${host}" == *'${dnsSuffix'* || (-n "${dns}" && "${host}" == *".${dns}") ]] &&
                ! grep -qxF "${host}" <<<"${aliases// /$'\n'}"; then
                fail "${apps}: ${release}'s CLAUDE_AGENT_GRAFANA_URL, ${url}, is this cluster's ingress, which resolves to" \
                    "the Mac's loopback in its pods, without a runner.hostAliases entry with an IP for ${host}, e.g." \
                    "\${clusterIP}"
            fi
        else
            [[ -n "${region}" ]] ||
                fail "${apps}: ${release} doesn't set AWS_REGION in runner.extraEnv, EKS Pod Identity doesn't set it"
            if [[ -f "${eks_config}" ]] && ! grep -qxF "${namespace}" <<<"${namespaces}"; then
                fail "${apps}: ${release}'s namespace, ${namespace}, isn't in ${eks_config}'s claude_agent_namespaces," \
                    "so its claude-runner-sa has no read-only AWS role"
            fi
        fi
    done < <(CHART="${ARC_RUNNERS_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | select(.name | test("^claude-")) | . as $app | .releases // [] | .[] |
        select(.chart == strenv(CHART)) | .values as $values | ($values.runner.extraEnv // []) as $env |
        [$app.name + ", release " + .name, $app.namespace,
            ([$app.secrets // {} | to_entries | .[] | select((.key | split("/") | .[-1]) == "claude-grafana-viewer-token" and
                (.value.external // false | tostring) == "true") | .key] | .[0] // ""),
            ([$values.runner.envFromSecrets // [] | .[] | select(. == "claude-grafana-viewer-token")] | length > 0),
            ([$env[] | select(.name == "CLAUDE_AGENT_GRAFANA_URL") | .value // ""] | .[0] // "" | tostring),
            ([$env[] | select(.name == "CLAUDE_AGENT_GRAFANA_CA_FILE") | .value // ""] | .[0] // "" | tostring),
            ($values.customCA.enabled // false),
            ([$env[] | select(.name == "AWS_REGION") | .value // ""] | .[0] // "" | tostring),
            ([$values.runner.hostAliases // [] | .[] | select((.ip // "" | tostring) != "") | .hostnames // [] | .[]] |
                join(" "))] | @tsv' "${apps}" |
        tr '\t' '\037')
    # Every namespace in claude_agent_namespaces is a claude-* app's, so the role isn't given to another namespace
    for ns in ${namespaces}; do
        NS="${ns}" yq --exit-status '[.spec.defaultValues.apps // [] | .[] | select((.name | test("^claude-")) and
            .namespace == strenv(NS))] | length > 0' "${apps}" > /dev/null ||
            fail "${eks_config}: claude_agent_namespaces names ${ns}, which isn't a claude-* app's namespace in ${apps}"
    done
}

# orchestrator_daily_review <apps.yaml> <cluster-config.yaml>: the claude-orchestrator's daily review, issue #483 and
# pc-dae-gitops/mac-k8s#250. Its newRelicApiKeySecret, when it names one, is one of the app's secrets, with its key, a
# ${...} reference to an environment variable, never the key in the file. config.dailyReview.enabled, when set, is a
# boolean, and when true: only on a kind cluster, as each cluster's session store holds only its own runners'
# transcripts and two servers would both update the same daily-review issue, with repo set, one of
# config.repositories, not left to default to the first, and, with newRelic.accountId, an account ID, digits, as
# release values only get cluster-config's variables, newRelic.region US or EU, newRelic.cluster set, and newRelicApiKeySecret, without which the sweep is off
function orchestrator_daily_review() {
    local apps="$1" kind values secret key value enabled repo account region cluster
    kind="$(yq -r '.data.kindCluster // "false"' "$2")"
    values="$(APP="${ORCHESTRATOR_APP}" yq -o=json -I=0 '[.spec.defaultValues.apps // [] | .[] |
        select(.name == strenv(APP)) | .releases // [] | .[] | .values // {}] | .[0] // {}' "${apps}")"
    [[ "${values}" != "{}" ]] || return 0
    secret="$(yq -r '.newRelicApiKeySecret.name // ""' <<<"${values}")"
    key="$(yq -r '.newRelicApiKeySecret.key // "new_relic_api_key"' <<<"${values}")"
    if [[ -n "${secret}" ]]; then
        # shellcheck disable=SC2016 # $s is a yq variable
        value="$(APP="${ORCHESTRATOR_APP}" S="${secret}" K="${key}" yq -r '[.spec.defaultValues.apps[] |
            select(.name == strenv(APP)) | .secrets // {} | to_entries | .[] |
            select((.key | split("/") | .[-1]) == strenv(S)) | .value] | .[0] // {} | .[strenv(K)] // "" | tostring' \
            "${apps}")"
        [[ "${value}" =~ ^\$\{[A-Za-z_][A-Za-z0-9_]*\}$ ]] ||
            fail "${apps}: ${ORCHESTRATOR_APP}'s newRelicApiKeySecret names ${secret} ${key}, but its ${secret} secret's" \
                "${key} is ${value:-unset}, not a \${...} reference to an environment variable, e.g." \
                "\${CLAUDE_NEWRELIC_API_KEY}, never put the key in the file"
    fi
    enabled="$(yq -r '.config.dailyReview // {} | select(has("enabled")) | .enabled | tag' <<<"${values}")"
    if [[ -n "${enabled}" && "${enabled}" != "!!bool" ]]; then
        fail "${apps}: ${ORCHESTRATOR_APP}'s config.dailyReview.enabled is a ${enabled}, not a boolean"
        return 0
    fi
    [[ "$(yq -r '.config.dailyReview.enabled // false' <<<"${values}")" == "true" ]] || return 0
    [[ "${kind}" == "true" ]] ||
        fail "${apps}: ${ORCHESTRATOR_APP}'s config.dailyReview is on on a cluster that isn't kind, only the kind" \
            "cluster's server has it, its session store holds only its own runners' transcripts and two servers would" \
            "both update the same daily-review issue"
    repo="$(yq -r '.config.dailyReview.repo // ""' <<<"${values}")"
    if [[ -z "${repo}" ]]; then
        fail "${apps}: ${ORCHESTRATOR_APP}'s config.dailyReview has no repo, it would default to the first of" \
            "config.repositories, set it"
    else
        R="${repo}" yq --exit-status '[.config.repositories // [] | .[] |
            select((.repo | downcase) == (strenv(R) | downcase))] | length > 0' <<<"${values}" > /dev/null ||
            fail "${apps}: ${ORCHESTRATOR_APP}'s config.dailyReview.repo ${repo} isn't one of config.repositories"
    fi
    account="$(yq -r '.config.dailyReview.newRelic.accountId // "" | tostring' <<<"${values}")"
    [[ -n "${account}" ]] || return 0
    # Digits, not ${NEWRELIC_ACCOUNT_ID}: release values only get flux/cluster-config.yaml's variables, not
    # deploy-apps.sh's, so the server would get the reference, refuse it and exit
    [[ "${account}" =~ ^[0-9]{1,12}$ ]] ||
        fail "${apps}: ${ORCHESTRATOR_APP}'s config.dailyReview.newRelic.accountId, ${account}, isn't an account ID," \
            "digits, release values only get flux/cluster-config.yaml's variables, so write the ID itself"
    region="$(yq -r '.config.dailyReview.newRelic.region // "US" | tostring' <<<"${values}")"
    [[ "${region}" == "US" || "${region}" == "EU" ]] ||
        fail "${apps}: ${ORCHESTRATOR_APP}'s config.dailyReview.newRelic.region, ${region}, isn't US or EU"
    cluster="$(yq -r '.config.dailyReview.newRelic.cluster // "" | tostring' <<<"${values}")"
    [[ -n "${cluster}" ]] ||
        fail "${apps}: ${ORCHESTRATOR_APP}'s config.dailyReview.newRelic has no cluster, set it to" \
            "the cluster's name in New Relic, e.g. \${clusterName}"
    [[ -n "${secret}" ]] ||
        fail "${apps}: ${ORCHESTRATOR_APP}'s config.dailyReview.newRelic has an accountId but no" \
            "newRelicApiKeySecret, so the server has no NEW_RELIC_API_KEY and the sweep is off"
}

# claude_newrelic <apps.yaml>: the Claude agent runner sets' read-only New Relic access, nr-query, #405 and
# pc-dae-gitops/mac-k8s#226. Once any claude-* app's arc-runners chart release has it, every one does, so no agent is
# left without it: a claude-newrelic-api-key secret, the path's basename, with NEW_RELIC_API_KEY, a ${...} reference to
# an environment variable, never a value, and CLAUDE_AGENT_NEWRELIC_ACCOUNT_ID, digits or a ${...} reference, the
# secret in runner.envFromSecrets, and CLAUDE_AGENT_NEWRELIC_REGION, US or EU, in runner.extraEnv. The account ID isn't
# also in runner.extraEnv, which would win over the secret's
function claude_newrelic() {
    local apps="$1" release secret key account env_from region env_account
    # shellcheck disable=SC2016 # $app, $env and $values are yq variables
    local rows
    rows="$(CHART="${ARC_RUNNERS_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | select(.name | test("^claude-")) | . as $app | .releases // [] | .[] |
        select(.chart == strenv(CHART)) | .values as $values | ($values.runner.extraEnv // []) as $env |
        ([$app.secrets // {} | to_entries | .[] | select((.key | split("/") | .[-1]) == "claude-newrelic-api-key") |
            .value] | .[0] // {}) as $secret |
        [$app.name + ", release " + .name,
            ([$app.secrets // {} | to_entries | .[] | select((.key | split("/") | .[-1]) == "claude-newrelic-api-key")] |
                length > 0),
            ($secret.NEW_RELIC_API_KEY // "" | tostring),
            ($secret.CLAUDE_AGENT_NEWRELIC_ACCOUNT_ID // "" | tostring),
            ([$values.runner.envFromSecrets // [] | .[] | select(. == "claude-newrelic-api-key")] | length > 0),
            ([$env[] | select(.name == "CLAUDE_AGENT_NEWRELIC_REGION") | .value // ""] | .[0] // "" | tostring),
            ([$env[] | select(.name == "CLAUDE_AGENT_NEWRELIC_ACCOUNT_ID")] | length > 0)] | @tsv' "${apps}" |
        tr '\t' '\037')"
    # Nothing to check until a claude-* app has some of it, unless the cluster has no Grafana, when New Relic is the
    # agents' only observability, #405
    if [[ "$(CHART="${GRAFANA_CHART}" yq -r '[.spec.defaultValues.apps // [] | .[] | .releases // [] | .[] |
        select(.chart == strenv(CHART))] | length > 0' "${apps}")" == "true" ]]; then
        awk -F $'\037' '$2 == "true" || $5 == "true" || $6 != "" || $7 == "true" { found = 1 } END { exit !found }' \
            <<<"${rows}" || return 0
    fi
    while IFS=$'\037' read -r release secret key account env_from region env_account; do
        [[ -n "${release}" ]] || continue
        if [[ "${secret}" != "true" ]]; then
            fail "${apps}: ${release} has no claude-newrelic-api-key secret, as the other claude-* apps have or, with no" \
                "grafana app, every one needs, the agent has no New Relic access"
            continue
        fi
        [[ "${key}" =~ ^\$\{[A-Za-z_][A-Za-z0-9_]*\}$ ]] ||
            fail "${apps}: ${release}'s claude-newrelic-api-key NEW_RELIC_API_KEY isn't a \${...} reference to an" \
                "environment variable, e.g. \${CLAUDE_NEWRELIC_API_KEY}, never put the key in the file"
        [[ "${account}" =~ ^([0-9]+|\$\{[A-Za-z_][A-Za-z0-9_]*\})$ ]] ||
            fail "${apps}: ${release}'s claude-newrelic-api-key CLAUDE_AGENT_NEWRELIC_ACCOUNT_ID, ${account:-unset}, isn't" \
                "an account ID or a \${...} reference, e.g. \${NEWRELIC_ACCOUNT_ID}"
        [[ "${env_from}" == "true" ]] ||
            fail "${apps}: ${release} doesn't have claude-newrelic-api-key in runner.envFromSecrets"
        [[ "${region}" == "US" || "${region}" == "EU" ]] ||
            fail "${apps}: ${release} doesn't set CLAUDE_AGENT_NEWRELIC_REGION in runner.extraEnv to US or EU," \
                "${region:-unset}"
        [[ "${env_account}" != "true" ]] ||
            fail "${apps}: ${release} sets CLAUDE_AGENT_NEWRELIC_ACCOUNT_ID in runner.extraEnv, which wins over the" \
                "claude-newrelic-api-key secret's, set it in the secret only"
    done <<<"${rows}"
}

# nr_agent_logs <apps.yaml>: every release of the observability ./newrelic/nr-agent chart sends the platform's and the
# runners' logs, NR_AGENT_LOG_NAMESPACES, so New Relic's KubePodLogErrors and KubePodLogWarnings cover them as Grafana's
# rules on Loki did, #405: it sets logs.excludeNamespaces, as the chart's default leaves them out, to a list without
# them, and logs.namespaces, when set, doesn't leave them out either
function nr_agent_logs() {
    local apps="$1" release set excluded only ns needed
    # An array, so arc-* and the like aren't expanded as file names
    read -ra needed <<<"${NR_AGENT_LOG_NAMESPACES}"
    # shellcheck disable=SC2016 # $app is a yq variable
    while IFS=$'\037' read -r release set excluded only; do
        [[ -n "${release}" ]] || continue
        if [[ "${set}" != "true" ]]; then
            fail "${apps}: ${release} doesn't set logs.excludeNamespaces, the chart's default doesn't send the logs of" \
                "${NR_AGENT_LOG_NAMESPACES}, so New Relic's log alerts don't cover them"
            continue
        fi
        for ns in "${needed[@]}"; do
            grep -qxF -- "${ns}" <<<"${excluded// /$'\n'}" &&
                fail "${apps}: ${release}'s logs.excludeNamespaces has ${ns}, whose logs New Relic's log alerts need"
            if [[ -n "${only}" ]] && ! grep -qxF -- "${ns}" <<<"${only// /$'\n'}"; then
                fail "${apps}: ${release}'s logs.namespaces leaves out ${ns}, whose logs New Relic's log alerts need"
            fi
        done
    done < <(CHART="${NR_AGENT_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] | select(.chart == strenv(CHART)) |
        [$app.name + ", release " + .name,
            ((.values.logs // {}) | has("excludeNamespaces")),
            (.values.logs.excludeNamespaces // [] | join(" ")),
            (.values.logs.namespaces // [] | join(" "))] | @tsv' "${apps}" | tr '\t' '\037')
}

# nr_agent_log_lines <apps.yaml>: each nr-agent release sets logs.excludeLines, which replace the chart's, and they drop
# the sample lines below warn and keep the warn, error and unlevelled ones, in each format the cluster's logs have, so
# New Relic gets warn and above, as issue #405 asks, and its log alerts still see every warning and error. Matched with
# Python's re, whose syntax these patterns share with Fluent Bit's Onigmo
function nr_agent_log_lines() {
    local apps="$1" release set
    # shellcheck disable=SC2016 # $app is a yq variable
    while IFS=$'\037' read -r release set; do
        [[ -n "${release}" ]] || continue
        if [[ "${set}" != "true" ]]; then
            fail "${apps}: ${release} doesn't set logs.excludeLines, the chart's default sends info lines to New Relic"
            continue
        fi
        RELEASE="${release}" CHART="${NR_AGENT_CHART}" yq -o json '.spec.defaultValues.apps // [] | .[] | . as $app |
            .releases // [] | .[] | select(.chart == strenv(CHART) and $app.name + ", release " + .name ==
            strenv(RELEASE)) | .values.logs.excludeLines' "${apps}" | python3 -I -c '
import json, re, sys
patterns = [re.compile(p) for p in json.load(sys.stdin)]
ESC = "\x1b"
dropped = [
    "{\"level\":\"info\",\"ts\":\"2026-12-31T12:34:07Z\",\"msg\":\"Reconciliation finished\"}",
    "level=info ts=2026-12-31T12:33:59Z caller=instance.go:652 msg=\"completed block\"",
    "2026-12-31T12:34:04.275Z [INFO]  expiration: revoked lease: lease_id=auth/kubernetes/login/h1",
    "2026-12-31T12:34:07Z\tINFO\tlistener-app.listener\tGetting next message\t{\"lastMessageID\": 1}",
    "2026-12-31T12:12:59.722Z  INFO 1 --- [voters-api] [nio-8080-exec-1] o.s.web.servlet.DispatcherServlet : Completed",
    "2026-12-31 12:34:25,611 INFO claude_orchestrator.sessions: \"GET /v1/sessions/1 HTTP/1.1\" 404 -",
    ESC + "[90m2026-12-31T12:34:22Z" + ESC + "[0m " + ESC + "[32mINF" + ESC + "[0m warnings.go:107 > Warning: deprecated",
    "I1231 12:34:25.889990       1 main.go:320] Handling node with IPs: map[172.18.0.3:{}]",
    "2026-12-31 12:15:28.946 UTC [24] LOG:  checkpoint complete: wrote 116 buffers",
    "level=debug msg=\"cache hit\"",
    "10.244.0.1 - - [31/Dec/2026:12:00:00 +0000] \"GET /healthz HTTP/1.1\" 200 2",
]
kept = [
    "{\"level\":\"error\",\"ts\":\"2026-12-31T12:34:07Z\",\"msg\":\"Reconciliation failed\"}",
    "level=warn ts=2026-12-31T12:33:59Z msg=\"slow block\"",
    "2026-12-31T12:34:04.275Z [WARN]  core: lease renewal failed",
    "2026-12-31T12:34:04.275Z [ERROR] core: failed to get info about the lease",
    "2026-12-31T12:34:07Z\tERROR\tlistener-app.listener\tFailed to get the next message",
    "2026-12-31T12:12:59.722Z  WARN 1 --- [voters-api] [main] o.h.e.j.e.i.JdbcEnvironmentInitiator : Slow",
    "2026-12-31 12:34:25,611 ERROR claude_orchestrator.orchestrator: run failed, see the info below",
    ESC + "[90m2026-12-31T12:34:22Z" + ESC + "[0m " + ESC + "[33mWRN" + ESC + "[0m policy failed",
    "W1231 12:34:25.889990       1 reflector.go:561] failed to list: forbidden",
    "E1231 12:34:25.889990       1 controller.go:114] error syncing: info not found",
    "2026-12-31 12:15:28.946 UTC [24] ERROR:  relation \"voters\" does not exist",
    "2026-12-31 12:34:22Z: Job yaml completed with result: Failed",
]
bad = ["drops " + repr(line) for line in kept if any(p.search(line) for p in patterns)]
bad += ["keeps " + repr(line) for line in dropped if not any(p.search(line) for p in patterns)]
if bad:
    sys.exit("\n".join(bad))
' || fail "${apps}: ${release}'s logs.excludeLines don't drop only the lines below warn"
    done < <(CHART="${NR_AGENT_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] | select(.chart == strenv(CHART)) |
        [$app.name + ", release " + .name, ((.values.logs // {}) | has("excludeLines"))] | @tsv' "${apps}" |
        tr '\t' '\037')
}

# newrelic_tf_vars <apps.yaml>: an app whose infra is pc-dae/observability's newrelic/flux has a tf-vars secret with
# account_id, api_key and github_token, each an environment variable deploy-apps.sh substitutes, never a value in Git.
# Without github_token, New Relic's alerts raise no issues, #405
function newrelic_tf_vars() {
    local apps="$1" app key value
    while IFS=$'\037' read -r app; do
        [[ -n "${app}" ]] || continue
        for key in account_id api_key github_token; do
            value="$(APP="${app}" KEY="${key}" yq -r '.spec.defaultValues.apps[] | select(.name == strenv(APP)) |
                .secrets["tf-vars"][strenv(KEY)] // ""' "${apps}")"
            if [[ -z "${value}" ]]; then
                fail "${apps}: ${app}'s tf-vars secret has no ${key}, which New Relic's Terraform needs"
            elif [[ ! "${value}" =~ ^\$\{[A-Z][A-Z0-9_]*\}$ ]]; then
                fail "${apps}: ${app}'s tf-vars ${key} isn't an environment variable, e.g. \${NEWRELIC_GITHUB_TOKEN}:" \
                    "never commit a key or token"
            fi
        done
    done < <(yq -r '.spec.defaultValues.apps // [] | .[] | select(.infra.path == "newrelic/flux" and
        .source.sourceGitHubRepo == "observability") | .name' "${apps}")
}

# app_namespaces <apps.yaml>: no two apps share a namespace, as mac-k8s's apps ResourceSet makes a namespace-<namespace>
# Kustomization, a SecretStore and a Vault role for each app's namespace, so a second app in it would clash, #405
function app_namespaces() {
    local apps="$1" dup
    dup="$(yq -r '[.spec.defaultValues.apps // [] | .[] | .namespace] | group_by(.) | .[] | select(length > 1) | .[0]' \
        "${apps}")"
    [[ -z "${dup}" ]] || while read -r ns; do
        fail "${apps}: more than one app has namespace ${ns}, $(NS="${ns}" yq -r '[.spec.defaultValues.apps[] |
            select(.namespace == strenv(NS)) | .name] | join(", ")' "${apps}"), give each app its own"
    done <<<"${dup}"
}

# infra_depends <apps.yaml> <cluster-config.yaml>: an app's infra, its Terraform objects, dependsOn the Kustomization
# that deploys tofu-controller on the cluster, so its Terraform objects aren't applied before their CRD: tofu-controller
# on a kind cluster, which mac-k8s's setup.sh writes when an app has infra, pc-dae-gitops/mac-k8s#229, core-eks on an
# EKS cluster, infra.path is set, and the app has no source.sourceSecret, which deadlocks mac-k8s's apps ResourceSet,
# pc-dae-gitops/mac-k8s#233, #405
function infra_depends() {
    local apps="$1" kind want app path depends
    kind="$(yq -r '.data.kindCluster // "false"' "$2")"
    want="core-eks"
    [[ "${kind}" != "true" ]] || want="tofu-controller"
    # shellcheck disable=SC2016 # yq expression
    while IFS=$'\037' read -r app path depends secret; do
        [[ -n "${app}" ]] || continue
        [[ -n "${path}" ]] || fail "${apps}: ${app}'s infra has no path"
        [[ -z "${secret}" ]] || fail "${apps}: ${app} has infra and source.sourceSecret, ${secret}: mac-k8s's apps" \
            "ResourceSet copies it to flux-system before its ExternalSecret exists, which fails the whole ResourceSet," \
            "pc-dae-gitops/mac-k8s#233, use a public source repository"
        grep -qxF "${want}" <<<"${depends// /$'\n'}" ||
            fail "${apps}: ${app}'s infra.dependsOn doesn't have ${want}, which deploys tofu-controller on this cluster"
    done < <(yq -r '.spec.defaultValues.apps // [] | .[] | select(.infra != null) |
        [.name, (.infra.path // ""), (.infra.dependsOn // [] | join(" ")), (.source.sourceSecret // "")] | @tsv' \
        "${apps}" | tr '\t' '\037')
}

# infra <apps.yaml> <app index> <cluster-config.yaml>: an app's infra, the manifests at infra.path in its source
# repository at its sourceBranch, built with kubectl kustomize and substituted as the apps ResourceSet's <app>-infra
# Kustomization does, with appName, nameSpace and sourceBranch, the cluster-config and, when the cluster's flux folder
# has one, tf-config, then validated with kubeconform, #405. A variable with no value and no default fails the check
function infra() {
    local apps="$1" app_index="$2" cluster_config="$3" prefix app namespace path server org repository branch repo
    local dir tf_config
    prefix=".spec.defaultValues.apps[${app_index}]"
    app="$(yq -r "${prefix}.name" "${apps}")"
    namespace="$(yq -r "${prefix}.namespace" "${apps}")"
    path="$(yq -r "${prefix}.infra.path // \"\"" "${apps}")"
    path="${path#./}"
    server="$(yq -r "${prefix}.source.sourceGitServer // \"github.com\"" "${apps}")"
    org="$(yq -r "${prefix}.source.sourceGitHubOrg // \"\"" "${apps}")"
    repository="$(yq -r "${prefix}.source.sourceGitHubRepo // \"\"" "${apps}")"
    branch="$(yq -r "${prefix}.source.sourceBranch // \"main\"" "${apps}")"
    if [[ -z "${org}" || -z "${repository}" ]]; then
        fail "${apps}: ${app} has infra but no source repository, sourceGitHubOrg and sourceGitHubRepo"
        return
    fi
    echo "--- ${apps}: ${app}, infra ${path}, ${org}/${repository} ${branch}"
    if ! repo="$(source_repo "${server}" "${org}" "${repository}" "${branch}")" || [[ ! -d "${repo}/${path}" ]]; then
        fail "${apps}: ${app}'s infra.path, ${path}, isn't in ${org}/${repository} at ${branch}"
        return
    fi
    dir="${work}/${app}-infra"
    mkdir -p "${dir}"
    yq -o json '.data // {}' "${cluster_config}" > "${dir}/cluster-config.json"
    tf_config="$(dirname "${cluster_config}")/tf-config.yaml"
    if [[ -f "${tf_config}" ]]; then
        yq -o json '.data // {}' "${tf_config}" > "${dir}/tf-config.json"
    else
        echo '{}' > "${dir}/tf-config.json"
    fi
    jq -s --arg app "${app}" --arg namespace "${namespace}" --arg branch "${branch}" \
        '.[0] * .[1] * {"appName": $app, "nameSpace": $namespace, "sourceBranch": $branch}' \
        "${dir}/cluster-config.json" "${dir}/tf-config.json" > "${dir}/variables.json"
    if ! kubectl kustomize "${repo}/${path}" > "${dir}/built.yaml" 2> "${dir}/kustomize.log"; then
        fail "${apps}: ${app}'s infra, ${path}, doesn't build: $(head -3 "${dir}/kustomize.log")"
        return
    fi
    if ! substitute "${dir}/variables.json" < "${dir}/built.yaml" > "${dir}/infra.yaml"; then
        fail "${apps}: ${app}'s infra, ${path}, has a variable with no value"
        return
    fi
    kubeconform_check "${dir}/infra.yaml" || fail "${apps}: ${app}'s infra, ${path}, isn't valid"
}

# pushed_secrets <apps.yaml>: when an app has a { pushed: true } secret, e.g. the grafana app's Claude agent token, #330,
# when rendered, or with MAC_K8S_DIR set, mac-k8s's deploy-apps.sh and apps ResourceSet know the marker: an older
# deploy-apps.sh would write no policy for it, so the PushSecret is refused, and an older ResourceSet would render an
# ExternalSecret for it, which never syncs and holds up the app's namespace, see pc-dae-gitops/mac-k8s#179
function pushed_secrets() {
    local apps="$1" file
    yq --exit-status '[.spec.defaultValues.apps // [] | .[] | .secrets // {} | .[] |
        select((.pushed // false | tostring) == "true")] | length > 0' "${apps}" > /dev/null || return 0
    [[ "${render}" == "true" || -n "${MAC_K8S_DIR:-}" ]] || return 0
    for file in bin/deploy-apps.sh local-cluster/resourcesets/apps.yaml; do
        # A test's stand-in for mac-k8s may only have the charts it needs
        [[ -f "$(mac_k8s)/${file}" ]] || continue
        grep -q 'pushed' "$(mac_k8s)/${file}" ||
            fail "${apps}: an app has a { pushed: true } secret, but mac-k8s's ${file} at" \
                "${MAC_K8S_DIR:-${MAC_K8S_REF}} doesn't know the marker, see pc-dae-gitops/mac-k8s#179"
    done
}

# deploy_hooks <apps.yaml>: an app's deploy.preScript and deploy.postScript, which mac-k8s's deploy-apps.sh runs with
# Vault's root token before and after it configures the app, pc-dae-gitops/mac-k8s#207, follow the rules deploy-apps.sh
# checks: deploy is a map with only those two keys, each a string path relative to the repository's top level folder,
# without .. segments or whitespace, to a file tracked by git and executable. And this repository's: under bin/apps/, so
# bin/ci-changes.sh runs these checks when a hook changes, executable in git's index, mode 100755, as CI's checkout and
# a human's clone take the mode from there, and passing shellcheck. When rendered, or with MAC_K8S_DIR set, mac-k8s's
# deploy-apps.sh knows the setting, as an older one would ignore it and the hook would never run
function deploy_hooks() {
    local apps="$1" bad repo hooks app kind script mode
    yq --exit-status '[.spec.defaultValues.apps // [] | .[] | select(.deploy != null)] | length > 0' "${apps}" \
        > /dev/null 2>&1 || return 0
    # No variable before the kind test, yq 4.45 then tests the wrong node
    bad="$(yq '.spec.defaultValues.apps // [] | .[] | select(.deploy != null) | select((.deploy | kind) != "map") |
        .name + " deploy"' "${apps}")
$(yq '.spec.defaultValues.apps // [] | .[] | select((.deploy | kind) == "map") | .name as $n | .deploy | to_entries |
        .[] | select((.key != "preScript" and .key != "postScript") or (.value | tag) != "!!str") |
        $n + " deploy." + .key' "${apps}")"
    bad="$(grep -v '^$' <<< "${bad}" || true)"
    if [[ -n "${bad}" ]]; then
        fail "${apps}: invalid deploy settings, deploy may only have preScript and postScript, each a path:" \
            "${bad//$'\n'/, }"
        return
    fi
    # A copy of a cluster's apps.yaml outside the repository, e.g. bin/ci-apps-restored.sh's, checks its scripts in
    # CI_APPS_REPO, the repository it was copied from
    if ! repo="$(git -C "$(dirname "${apps}")" rev-parse --show-toplevel 2> /dev/null)"; then
        if [[ -z "${CI_APPS_REPO:-}" ]] || ! repo="$(git -C "${CI_APPS_REPO}" rev-parse --show-toplevel 2> /dev/null)"
        then
            fail "${apps}: has deploy scripts but isn't in a git repository, deploy-apps.sh only runs tracked files"
            return
        fi
    fi
    hooks="$(yq '.spec.defaultValues.apps // [] | .[] | select(.deploy != null) | .name as $n | .deploy |
        to_entries | .[] | $n + " " + .key + " " + .value' "${apps}")"
    while read -r app kind script; do
        [[ -n "${app}" ]] || continue
        if [[ -z "${script}" || "${script}" == /* || "/${script}/" == */../* || "/${script}/" == */./* ||
            "${script}" =~ [[:space:]] ]]; then
            fail "${apps}: ${app} deploy.${kind} \"${script}\" must be a path relative to the repository's top level" \
                "folder, without . or .. segments or whitespace"
            continue
        fi
        if [[ "${script}" != bin/apps/*.sh || "${script}" == bin/apps/*/* ]]; then
            fail "${apps}: ${app} deploy.${kind} ${script} isn't a bin/apps/*.sh script, keep the apps' deploy scripts" \
                "there, so bin/ci-changes.sh checks them when they change"
            continue
        fi
        if [[ -L "${repo}/${script}" || ! -f "${repo}/${script}" ]]; then
            fail "${apps}: ${app} deploy.${kind} ${script} isn't a file in ${repo}"
            continue
        fi
        mode="$(git -C "${repo}" ls-files --stage -- "${script}" | cut -d' ' -f1)"
        if [[ -z "${mode}" ]]; then
            fail "${apps}: ${app} deploy.${kind} ${script} isn't tracked by git, deploy-apps.sh refuses it"
            continue
        fi
        if [[ "${mode}" != "100755" || ! -x "${repo}/${script}" ]]; then
            fail "${apps}: ${app} deploy.${kind} ${script} isn't executable in git, mode ${mode}, deploy-apps.sh" \
                "refuses it, run git update-index --chmod=+x ${script}"
            continue
        fi
        if ! command -v shellcheck > /dev/null; then
            "${ROOT_DIR}/bin/ci-tools.sh" shellcheck > /dev/null
            PATH="${HOME}/.local/bin:${PATH}"
        fi
        shellcheck -x "${repo}/${script}" >&2 ||
            fail "${apps}: ${app} deploy.${kind} ${script} doesn't pass shellcheck"
    done <<< "${hooks}"
    [[ "${render}" == "true" || -n "${MAC_K8S_DIR:-}" ]] || return 0
    [[ -f "$(mac_k8s)/bin/deploy-apps.sh" ]] || return 0
    grep -q 'preScript' "$(mac_k8s)/bin/deploy-apps.sh" ||
        fail "${apps}: an app has deploy scripts, but mac-k8s's bin/deploy-apps.sh at ${MAC_K8S_DIR:-${MAC_K8S_REF}}" \
            "doesn't run them, see pc-dae-gitops/mac-k8s#207"
}

# session_store <apps.yaml> <cluster-config.yaml>: the claude-orchestrator app, at most one in a cluster, its
# config.runnerPrefix local on a kind cluster and its Claude agent runner sets' prefix on another, with its GitHub App from environment variables and its repositories' namespaces the claude-* apps', and the Claude
# agent runner sets' sessionStore, on, at the server's Service, for exactly the namespaces it lets in, when the cluster
# has it, otherwise off
function session_store() {
    local apps="$1" kind count orchestrator_ns want_url key value release namespace enabled url ns prefix name chart
    local actions repo kind_tag
    kind="$(yq -r '.data.kindCluster // "false"' "$2")"
    count="$(APP="${ORCHESTRATOR_APP}" yq '[.spec.defaultValues.apps // [] | .[] | select(.name == strenv(APP))] |
        length' "${apps}")"
    if [[ "${count}" -gt 1 ]]; then
        fail "${apps}: ${count} ${ORCHESTRATOR_APP} apps, two servers in a cluster would both nudge and merge"
    fi
    orchestrator_ns=""
    if [[ "${count}" -gt 0 ]]; then
        orchestrator_ns="$(APP="${ORCHESTRATOR_APP}" yq -r '[.spec.defaultValues.apps[] |
            select(.name == strenv(APP))] | .[0].namespace' "${apps}")"
        # The RUNNER_PREFIX value whose repositories this cluster's server manages, so the kind and EKS clusters'
        # servers never both manage one: local on a kind cluster, the prefix of the cluster's Claude agent runner sets
        # on another, e.g. aws
        prefix="$(APP="${ORCHESTRATOR_APP}" yq -r '[.spec.defaultValues.apps[] | select(.name == strenv(APP)) |
            .releases // [] | .[] | .values.config.runnerPrefix // ""] | .[0] // "" | tostring' "${apps}")"
        if [[ "${kind}" == "true" ]]; then
            [[ "${prefix}" == "local" ]] ||
                fail "${apps}: ${ORCHESTRATOR_APP}'s config.runnerPrefix is \"${prefix}\", not local, on a kind" \
                    "cluster, its server must manage the repositories whose RUNNER_PREFIX is unset or local"
        elif [[ ! "${prefix}" =~ ^[A-Za-z0-9][A-Za-z0-9-]*$ || "${prefix}" == "local" ]]; then
            fail "${apps}: ${ORCHESTRATOR_APP}'s config.runnerPrefix is \"${prefix}\", on a cluster that isn't kind" \
                "it must be the RUNNER_PREFIX that moves jobs to this cluster, e.g. aws, or it and the kind" \
                "cluster's server would both nudge and merge"
        else
            while read -r name; do
                [[ -z "${name}" || "${name}" == "${prefix}-"* ]] ||
                    fail "${apps}: ${ORCHESTRATOR_APP}'s config.runnerPrefix is ${prefix}, but Claude agent runner" \
                        "set ${name} doesn't start with ${prefix}-, RUNNER_PREFIX ${prefix} doesn't move jobs here"
            done < <(CHART="${ARC_RUNNERS_CHART}" yq -r '.spec.defaultValues.apps // [] | .[] |
                select(.name | test("^claude-")) | .releases // [] | .[] | select(.chart == strenv(CHART)) |
                .values.runnerScaleSetName // ""' "${apps}")
        fi
        # The alert context bundle gathers the cluster sections, pods, events and Flux Ready conditions, only when
        # config.contextBundle.cluster names the cluster, issue #516. On a kind cluster it must be a variable, e.g.
        # ${clusterName}, so it follows the cluster's name rather than a literal that goes stale
        if [[ "${kind}" == "true" ]]; then
            value="$(APP="${ORCHESTRATOR_APP}" yq -r '[.spec.defaultValues.apps[] | select(.name == strenv(APP)) |
                .releases // [] | .[] | .values.config.contextBundle.cluster // ""] | .[0] // "" | tostring' \
                "${apps}")"
            [[ "${value}" =~ ^\$\{[A-Za-z_][A-Za-z0-9_]*\}$ ]] ||
                fail "${apps}: ${ORCHESTRATOR_APP}'s config.contextBundle.cluster is \"${value}\", not a variable, e.g." \
                    "\${clusterName}, on a kind cluster, its alert context bundles would hold only the merges"
        fi
        # dryRun switches the server between logging what it would do and doing it, so it must be a real boolean, not
        # a string such as "false"
        value="$(APP="${ORCHESTRATOR_APP}" yq -r '[.spec.defaultValues.apps[] | select(.name == strenv(APP)) |
            .releases // [] | .[] | .values.config // {} | select(has("dryRun")) | .dryRun | tag] | .[0] // ""' \
            "${apps}")"
        [[ -z "${value}" || "${value}" == "!!bool" ]] ||
            fail "${apps}: ${ORCHESTRATOR_APP}'s config.dryRun is a ${value}, not a boolean, set it to true or false"
        # The recovery actions API, issue #230: actions.enabled and actions.dryRun switch the server between refusing,
        # logging and acting, so they must be real booleans too
        for key in enabled dryRun; do
            value="$(APP="${ORCHESTRATOR_APP}" KEY="${key}" yq -r '[.spec.defaultValues.apps[] |
                select(.name == strenv(APP)) | .releases // [] | .[] | .values.config.actions // {} |
                select(has(strenv(KEY))) | .[strenv(KEY)] | tag] | .[0] // ""' "${apps}")"
            [[ -z "${value}" || "${value}" == "!!bool" ]] ||
                fail "${apps}: ${ORCHESTRATOR_APP}'s config.actions.${key} is a ${value}, not a boolean, set it to" \
                    "true or false"
        done
        actions="$(APP="${ORCHESTRATOR_APP}" yq -r '[.spec.defaultValues.apps[] | select(.name == strenv(APP)) |
            .releases // [] | .[] | .values.config.actions.enabled // false] | .[0] // false | tostring' "${apps}")"
        if [[ "${actions}" == "true" ]]; then
            # RBAC can't limit which fields the server's patches touch, the chart's ValidatingAdmissionPolicy does, so
            # it stays on with the actions. Both clusters run Kubernetes 1.30 or later, which it needs
            value="$(APP="${ORCHESTRATOR_APP}" yq -r '[.spec.defaultValues.apps[] | select(.name == strenv(APP)) |
                .releases // [] | .[] | .values.admissionPolicy.enabled] | .[0] | tostring' "${apps}")"
            [[ "${value}" != "false" ]] ||
                fail "${apps}: ${ORCHESTRATOR_APP} sets config.actions.enabled but turns admissionPolicy.enabled off," \
                    "nothing would hold its patches and deletes to the actions' rule but its own code"
            # An app's own deniedNamespaces replaces the chart's list, so it must still deny the system's and Flux's
            for ns in "${ORCHESTRATOR_DENIED_NAMESPACES[@]}"; do
                NS="${ns}" APP="${ORCHESTRATOR_APP}" yq --exit-status '[.spec.defaultValues.apps[] |
                    select(.name == strenv(APP)) | .releases // [] | .[] | .values.config.actions |
                    select(has("deniedNamespaces")) | select([.deniedNamespaces[] | select(. == strenv(NS))] | length == 0)] |
                    length == 0' "${apps}" > /dev/null ||
                    fail "${apps}: ${ORCHESTRATOR_APP}'s config.actions.deniedNamespaces doesn't name ${ns}, the agent" \
                        "could ask the server to delete or restart what runs there"
            done
        fi
        # A server that doesn't know runnerPrefix would manage every repository, whatever RUNNER_PREFIX says, and a
        # chart that doesn't know config.actions would leave the actions off, or the server refusing them
        if [[ "${render}" == "true" || -n "${MAC_K8S_DIR:-}" ]]; then
            chart="$(APP="${ORCHESTRATOR_APP}" yq -r '[.spec.defaultValues.apps[] | select(.name == strenv(APP)) |
                .releases // [] | .[] | .chart] | .[0] // ""' "${apps}")"
            if [[ -f "$(mac_k8s)/${chart}/values.yaml" ]]; then
                yq --exit-status '.config | has("runnerPrefix")' "$(mac_k8s)/${chart}/values.yaml" > /dev/null ||
                    fail "${apps}: mac-k8s's ${chart} at ${MAC_K8S_DIR:-${MAC_K8S_REF}} has no config.runnerPrefix, its" \
                        "server would manage every repository, whatever RUNNER_PREFIX says, see pc-dae-gitops/mac-k8s#120"
                if [[ "${actions}" == "true" ]]; then
                    yq --exit-status '.config.actions | has("enabled")' "$(mac_k8s)/${chart}/values.yaml" \
                        > /dev/null ||
                        fail "${apps}: ${ORCHESTRATOR_APP} sets config.actions.enabled, but mac-k8s's ${chart} at" \
                            "${MAC_K8S_DIR:-${MAC_K8S_REF}} has no config.actions, see pc-dae-gitops/mac-k8s#136"
                fi
            fi
        fi
        want_url="http://${ORCHESTRATOR_APP}.${orchestrator_ns}.svc:${ORCHESTRATOR_PORT}"
        for key in github_app_id github_app_private_key; do
            value="$(APP="${ORCHESTRATOR_APP}" KEY="${key}" yq -r '[.spec.defaultValues.apps[] |
                select(.name == strenv(APP))] | .[0].secrets["claude-orchestrator-github-app"][strenv(KEY)] // "" |
                tostring' "${apps}")"
            [[ "${value}" =~ ^\$\{[A-Za-z_][A-Za-z0-9_]*\}$ ]] ||
                fail "${apps}: ${ORCHESTRATOR_APP}'s claude-orchestrator-github-app secret's ${key} isn't an" \
                    "environment variable, e.g. \${GITHUB_CLAUDE_ORCHESTRATOR_APP_ID}"
        done
        # Each repository's namespace is a Claude agent runner set's
        while read -r ns; do
            [[ -n "${ns}" ]] || continue
            NS="${ns}" CHART="${ARC_RUNNERS_CHART}" yq --exit-status '[.spec.defaultValues.apps // [] | .[] |
                select((.name | test("^claude-")) and .namespace == strenv(NS) and
                ([.releases // [] | .[] | select(.chart == strenv(CHART))] | length > 0))] | length > 0' \
                "${apps}" > /dev/null ||
                fail "${apps}: ${ORCHESTRATOR_APP}'s config.repositories names namespace ${ns}, which isn't a" \
                    "Claude agent runner set's, a claude-* app's"
        done < <(APP="${ORCHESTRATOR_APP}" yq -r '[.spec.defaultValues.apps[] | select(.name == strenv(APP))] |
            .[0].releases // [] | .[] | .values.config.repositories // [] | .[] | .namespace // ""' "${apps}")
        # selfPaths, the path prefixes of a repository's files that make up the server's own release, after whose
        # merge it checks its rollout, pc-dae-gitops/mac-k8s#253 and issue #550: a list of non-empty relative paths,
        # matched as prefixes of the changed files' paths, so an absolute or ./ path would never match
        # shellcheck disable=SC2016 # $repo and $tag are yq variables
        while IFS=$'\037' read -r repo kind_tag value; do
            [[ -n "${repo}" ]] || continue
            if [[ "${kind_tag}" != "!!seq" ]]; then
                fail "${apps}: ${ORCHESTRATOR_APP}'s config.repositories entry ${repo}'s selfPaths is a ${kind_tag}," \
                    "not a list of paths"
                continue
            fi
            [[ -n "${value}" && "${value}" != /* && "${value}" != ./* && "${value}" != ../* &&
                "${value}" != *" "* && "${value}" != "null" ]] ||
                fail "${apps}: ${ORCHESTRATOR_APP}'s config.repositories entry ${repo} has selfPaths entry" \
                    "\"${value}\", which isn't a non-empty relative path, e.g. images/claude-orchestrator/"
        done < <(APP="${ORCHESTRATOR_APP}" yq -r '[.spec.defaultValues.apps[] | select(.name == strenv(APP))] |
            .[0].releases // [] | .[] | .values.config.repositories // [] | .[] | select(has("selfPaths")) |
            .repo as $repo | (.selfPaths | tag) as $tag |
            ((select($tag != "!!seq") | [$repo, $tag, ""]),
                (select($tag == "!!seq" and (.selfPaths | length) == 0) | [$repo, $tag, ""]),
                (select($tag == "!!seq") | .selfPaths[] | [$repo, $tag, (. | tostring)])) | @tsv' "${apps}" |
            tr '\t' '\037')
        # On the kind cluster, whose server mac-k8s releases, a merge of its image must start the rollout check, when
        # the server manages mac-k8s
        if [[ "${kind}" == "true" ]]; then
            APP="${ORCHESTRATOR_APP}" yq --exit-status '[.spec.defaultValues.apps[] | select(.name == strenv(APP)) |
                .releases // [] | .[] | .values.config.repositories // [] | .[] |
                select(.repo == "pc-dae-gitops/mac-k8s") |
                select([.selfPaths // [] | .[] | select(. == "images/claude-orchestrator/")] | length == 0)] |
                length == 0' "${apps}" > /dev/null ||
                fail "${apps}: ${ORCHESTRATOR_APP}'s config.repositories entry pc-dae-gitops/mac-k8s doesn't list" \
                    "images/claude-orchestrator/ in selfPaths, the server wouldn't check its own rollout after a" \
                    "merge that releases a new image, see issue #550"
        fi
    fi

    # shellcheck disable=SC2016 # $app is a yq variable
    while IFS=$'\037' read -r release namespace enabled url; do
        [[ -n "${release}" ]] || continue
        if [[ -z "${orchestrator_ns}" ]]; then
            [[ "${enabled}" != "true" ]] ||
                fail "${apps}: ${release} sets sessionStore.enabled, but the cluster has no ${ORCHESTRATOR_APP} app"
            continue
        fi
        if [[ "${enabled}" != "true" ]]; then
            fail "${apps}: ${release} doesn't set sessionStore.enabled, the agent can't carry on its last run's" \
                "conversation from the ${ORCHESTRATOR_APP} app's session store"
            continue
        fi
        [[ "${url}" == "${want_url}" ]] ||
            fail "${apps}: ${release}'s sessionStore.url, ${url}, isn't the ${ORCHESTRATOR_APP} app's Service, ${want_url}"
        NS="${namespace}" APP="${ORCHESTRATOR_APP}" yq --exit-status '[.spec.defaultValues.apps[] |
            select(.name == strenv(APP)) | .releases // [] | .[] | .values.config.repositories // [] | .[] |
            select(.namespace == strenv(NS))] | length > 0' "${apps}" > /dev/null ||
            fail "${apps}: ${release}'s namespace, ${namespace}, isn't in ${ORCHESTRATOR_APP}'s config.repositories," \
                "its NetworkPolicy and token check won't let the agent reach the session store"
    done < <(CHART="${ARC_RUNNERS_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | select(.name | test("^claude-")) | . as $app | .releases // [] | .[] |
        select(.chart == strenv(CHART)) |
        [$app.name + ", release " + .name, $app.namespace, (.values.sessionStore.enabled // false),
            (.values.sessionStore.url // "" | tostring)] | @tsv' "${apps}" | tr '\t' '\037')
}

# millicores <CPU quantity>: the quantity in millicores, e.g. 25m is 25, 0.1 is 100 and 2 is 2000, or nothing when it
# isn't a CPU quantity
function millicores() {
    if [[ "$1" =~ ^([0-9]+)m$ ]]; then
        echo "${BASH_REMATCH[1]}"
    elif [[ "$1" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
        awk -v cpu="$1" 'BEGIN {printf "%d\n", cpu * 1000 + 0.5}'
    fi
}

# listener <apps.yaml> <cluster-config.yaml>: on a cluster that isn't kind, the arc-runners chart releases that don't
# set listener.resources' CPU and memory requests, or request more than LISTENER_MAX_CPU_MILLICORES. The listener idles
# on a long poll, the chart's default requests, 500m and 1Gi each, left the EKS cluster's CD runners unschedulable
function listener() {
    local apps="$1" kind release cpu memory m
    kind="$(yq -r '.data.kindCluster // "false"' "$2")"
    [[ "${kind}" != "true" ]] || return 0
    # shellcheck disable=SC2016 # $app is a yq variable
    while IFS=$'\t' read -r release cpu memory; do
        [[ -n "${release}" ]] || continue
        if [[ -z "${cpu}" || -z "${memory}" ]]; then
            fail "${apps}: ${release} doesn't set listener.resources.requests' cpu and memory, the chart's defaults," \
                "500m and 1Gi, reserve far more than the idle listener uses"
            continue
        fi
        m="$(millicores "${cpu}")"
        if [[ -z "${m}" || "${m}" -gt "${LISTENER_MAX_CPU_MILLICORES}" ]]; then
            fail "${apps}: ${release} requests ${cpu} CPU for its listener, more than ${LISTENER_MAX_CPU_MILLICORES}m," \
                "the idle listener uses about 1m"
        fi
    done < <(CHART="${ARC_RUNNERS_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] | select(.chart == strenv(CHART)) |
        [$app.name + ", release " + .name, (.values.listener.resources.requests.cpu // "" | tostring),
            (.values.listener.resources.requests.memory // "" | tostring)] | @tsv' "${apps}")
}

# stdout_log <apps.yaml>: the arc-runners chart releases that don't set runner.env.printLogToStdout "0" or "false", on
# any cluster, as the kind cluster's logs go to Loki too, #295. The chart's default prints the runner's diagnostic log
# to stdout, and Loki counts its INFO lines that contain "error" as errors, firing KubePodLogErrors for every long
# job's runner pod
function stdout_log() {
    local apps="$1" release
    # shellcheck disable=SC2016 # $app is a yq variable
    while read -r release; do
        [[ -n "${release}" ]] || continue
        fail "${apps}: ${release} doesn't set runner.env.printLogToStdout \"0\", the chart's default prints the" \
            "runner's diagnostic log to stdout, which Loki counts the INFO lines that contain \"error\" of as errors"
    done < <(CHART="${ARC_RUNNERS_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] | select(.chart == strenv(CHART)) |
        (.values.runner.env.printLogToStdout | tostring) as $value | select($value != "0" and $value != "false") |
        $app.name + ", release " + .name' "${apps}")
}

# buildkit_limits <apps.yaml> <cluster-config.yaml>: on a cluster that isn't kind, the arc-runners chart releases with
# runner.buildkit.enabled that don't set runner.buildkit.resources.limits.cpu, or set more than
# BUILDKIT_MAX_CPU_MILLICORES. The chart's default, 4 CPUs, let one image build fill an EKS node
function buildkit_limits() {
    local apps="$1" kind release cpu m
    kind="$(yq -r '.data.kindCluster // "false"' "$2")"
    [[ "${kind}" != "true" ]] || return 0
    # shellcheck disable=SC2016 # $app is a yq variable
    while IFS=$'\t' read -r release cpu; do
        [[ -n "${release}" ]] || continue
        m="$(millicores "${cpu}")"
        if [[ -z "${m}" || "${m}" -gt "${BUILDKIT_MAX_CPU_MILLICORES}" ]]; then
            fail "${apps}: ${release} has BuildKit with a CPU limit of ${cpu:-none, the chart default 4}, set" \
                "runner.buildkit.resources.limits.cpu to no more than ${BUILDKIT_MAX_CPU_MILLICORES}m, so one build" \
                "can't fill a node"
        fi
    done < <(CHART="${ARC_RUNNERS_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] | select(.chart == strenv(CHART)) |
        select(.values.runner.buildkit.enabled == true) |
        [$app.name + ", release " + .name, (.values.runner.buildkit.resources.limits.cpu // "" | tostring)] | @tsv' \
        "${apps}")
}

# loki_requests <apps.yaml> <cluster-config.yaml>: on a cluster that isn't kind, the distributed loki chart releases
# that don't set every component's scaling.distributed.<component>.resources' CPU and memory requests. Without them the
# pods are BestEffort, and get almost no CPU when a runner fills their node
function loki_requests() {
    local apps="$1" kind release component cpu memory
    kind="$(yq -r '.data.kindCluster // "false"' "$2")"
    [[ "${kind}" != "true" ]] || return 0
    for component in "${LOKI_COMPONENTS[@]}"; do
        # shellcheck disable=SC2016 # $app is a yq variable
        while IFS=$'\t' read -r release cpu memory; do
            [[ -n "${release}" ]] || continue
            if [[ -z "${cpu}" || -z "${memory}" ]]; then
                fail "${apps}: ${release} doesn't set scaling.distributed.${component}.resources.requests' cpu and" \
                    "memory, the chart's are none, so its pods are BestEffort and starve on a busy node"
                continue
            fi
            loki_minimum "${apps}" "${release}" "${component}" "${cpu}" "${memory}"
        done < <(CHART="${LOKI_CHART}" COMPONENT="${component}" yq -r '
            .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
            select(.chart == strenv(CHART) and .values.mode == "distributed") |
            .values.scaling.distributed[strenv(COMPONENT)].resources.requests as $r |
            [$app.name + ", release " + .name, ($r.cpu // "" | tostring), ($r.memory // "" | tostring)] | @tsv' \
            "${apps}")
    done
}

# loki_minimum <apps.yaml> <release> <component> <cpu> <memory>: fails when the component's requests are below its
# LOKI_MIN_REQUESTS, e.g. the pattern ingester's, which starved at 50m on a runner's node so the distributors' pushes to
# it timed out
function loki_minimum() {
    local entry name min_cpu min_memory m mi
    for entry in "${LOKI_MIN_REQUESTS[@]}"; do
        IFS=: read -r name min_cpu min_memory <<<"${entry}"
        [[ "${name}" == "$3" ]] || continue
        m="$(millicores "$4")"
        if [[ -z "${m}" || "${m}" -lt "${min_cpu}" ]]; then
            fail "$1: $2 requests $4 CPU for scaling.distributed.$3, less than ${min_cpu}m, it starves on a busy node" \
                "and the distributors' requests to it time out"
        fi
        mi="$(mebibytes "$5")"
        if [[ -z "${mi}" || "${mi}" -lt "${min_memory}" ]]; then
            fail "$1: $2 requests $5 memory for scaling.distributed.$3, less than ${min_memory}Mi, it uses more"
        fi
    done
}

# mebibytes <memory quantity>: the quantity in Mi, rounded down, e.g. 512Mi is 512, 3Gi is 3072 and 1G is 953, or
# nothing when it isn't one this script understands
function mebibytes() {
    local n
    if [[ "$1" =~ ^([0-9]+)(Ki|Mi|Gi|Ti|k|M|G|T)?$ ]]; then
        n="${BASH_REMATCH[1]}"
        case "${BASH_REMATCH[2]}" in
            Ki) echo $((n / 1024)) ;;
            Mi) echo "${n}" ;;
            Gi) echo $((n * 1024)) ;;
            Ti) echo $((n * 1024 * 1024)) ;;
            k) echo $((n * 1000 / 1048576)) ;;
            M) echo $((n * 1000000 / 1048576)) ;;
            G) echo $((n * 1000000000 / 1048576)) ;;
            T) echo $((n * 1000000000000 / 1048576)) ;;
            *) echo $((n / 1048576)) ;;
        esac
    fi
}

# loki_limits <apps.yaml>: the loki chart releases, on any cluster and in either mode, that don't set
# loki.loki.limits_config's ingestion rate and burst above Loki's defaults, LOKI_LIMITS
function loki_limits() {
    local apps="$1" limit name default release value
    for limit in "${LOKI_LIMITS[@]}"; do
        name="${limit%%:*}"
        default="${limit#*:}"
        # shellcheck disable=SC2016 # $app is a yq variable
        while IFS=$'\t' read -r release value; do
            [[ -n "${release}" ]] || continue
            if ! [[ "${value}" =~ ^[0-9]+(\.[0-9]+)?$ ]] ||
                ! awk -v v="${value}" -v d="${default}" 'BEGIN { exit !(v > d) }'; then
                fail "${apps}: ${release} doesn't set loki.loki.limits_config.${name} above Loki's default" \
                    "${default}, the distributors reject bursts of logs and log an error for each"
            fi
        done < <(CHART="${LOKI_CHART}" NAME="${name}" yq -r '
            .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
            select(.chart == strenv(CHART)) |
            [$app.name + ", release " + .name, (.values.loki.loki.limits_config[strenv(NAME)] // "" | tostring)] |
            @tsv' "${apps}")
    done
}

# mimir_kind <apps.yaml> <cluster-config.yaml>: on a kind cluster, the mimir chart releases that don't set mode
# monolithic, and the victoria-metrics apps and chart releases: the kind cluster's metrics store is a monolithic Mimir
function mimir_kind() {
    local apps="$1" kind release
    kind="$(yq -r '.data.kindCluster // "false"' "$2")"
    [[ "${kind}" == "true" ]] || return 0
    # shellcheck disable=SC2016 # $app is a yq variable
    while read -r release; do
        [[ -n "${release}" ]] || continue
        fail "${apps}: ${release} doesn't set mode: monolithic, the distributed Mimir, with MinIO and Kafka, doesn't" \
            "fit on a kind cluster"
    done < <(CHART="${MIMIR_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select(.chart == strenv(CHART) and (.values.mode // "") != "monolithic") | $app.name + ", release " + .name' \
        "${apps}")
    # shellcheck disable=SC2016 # $app is a yq variable
    while read -r release; do
        [[ -n "${release}" ]] || continue
        fail "${apps}: ${release} doesn't set monolithic.storage.storageClass: ${MIMIR_KIND_STORAGE_CLASS}, the kind" \
            "storage class whose files support the extended attributes Mimir's filesystem bucket writes, issue #290"
    done < <(CHART="${MIMIR_CHART}" CLASS="${MIMIR_KIND_STORAGE_CLASS}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select(.chart == strenv(CHART) and (.values.mode // "") == "monolithic" and
            (.values.monolithic.storage.storageClass // "") != strenv(CLASS)) | $app.name + ", release " + .name' \
        "${apps}")
    # shellcheck disable=SC2016 # $app is a yq variable
    while read -r release; do
        [[ -n "${release}" ]] || continue
        fail "${apps}: ${release} doesn't set monolithic.storage.persistentVolumeClaimRetentionPolicy.whenDeleted:" \
            "Delete, so the orchestrator, which can delete the StatefulSet but not a PVC, can't replace its volume," \
            "issue #290"
    done < <(CHART="${MIMIR_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select(.chart == strenv(CHART) and (.values.mode // "") == "monolithic" and
            (.values.monolithic.storage.persistentVolumeClaimRetentionPolicy.whenDeleted // "") != "Delete") |
        $app.name + ", release " + .name' "${apps}")
    # shellcheck disable=SC2016 # $app is a yq variable
    while read -r release; do
        [[ -n "${release}" ]] || continue
        fail "${apps}: ${release} is VictoriaMetrics, a kind cluster's metrics store is the mimir app's monolithic Mimir"
    done < <(yq -r '.spec.defaultValues.apps // [] | .[] | select(.name == "victoria-metrics") | .name' "${apps}"
        CHART="${VICTORIA_METRICS_CHART}" yq -r '.spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] |
            .[] | select(.chart == strenv(CHART)) | $app.name + ", release " + .name' "${apps}")
}

# grafana_kind_persistence <apps.yaml> <cluster-config.yaml>: on a kind cluster, the grafana chart releases that don't
# set grafana.persistence.enabled true, so a restart of Grafana loses its alert state and resolved notifications
function grafana_kind_persistence() {
    local apps="$1" kind release
    kind="$(yq -r '.data.kindCluster // "false"' "$2")"
    [[ "${kind}" == "true" ]] || return 0
    # shellcheck disable=SC2016 # $app is a yq variable
    while read -r release; do
        [[ -n "${release}" ]] || continue
        fail "${apps}: ${release} doesn't set grafana.persistence.enabled: true, Grafana's alert state is lost when its" \
            "pod restarts, and the issues of alerts that resolve meanwhile are never closed"
    done < <(CHART="${GRAFANA_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select(.chart == strenv(CHART) and (.values.grafana.persistence.enabled // false | tostring) != "true") |
        $app.name + ", release " + .name' "${apps}")
}

# mimir_rendered_monolithic <values.yaml> <rendered mimir chart> <description>: in monolithic mode, the chart rendered
# the StatefulSet mimir and the Service mimir-gateway, and no HelmRelease of mimir-distributed, the distributed Mimir an
# observability main older than the mimir chart's 0.2.0 renders whatever mode says
function mimir_rendered_monolithic() {
    [[ "$(yq -r '.mode // ""' "$1")" == "monolithic" ]] || return 0
    [[ -n "$(yq ea -r 'select(.kind == "StatefulSet" and .metadata.name == "mimir") | .metadata.name' "$2")" ]] ||
        fail "$3: mode is monolithic but there is no StatefulSet mimir, the observability repository's mimir chart" \
            "is older than 0.2.0, see pc-dae/observability#46"
    [[ -n "$(yq ea -r 'select(.kind == "Service" and .metadata.name == "mimir-gateway") | .metadata.name' "$2")" ]] ||
        fail "$3: mode is monolithic but there is no Service mimir-gateway, which the otel gateway and Grafana use"
    [[ -z "$(yq ea -r 'select(.kind == "HelmRelease" and .spec.chart.spec.chart == "mimir-distributed") |
        .metadata.name' "$2")" ]] ||
        fail "$3: mode is monolithic but the chart renders a HelmRelease of mimir-distributed, the distributed Mimir"
}

# seconds <duration>: a Go duration of whole hours, minutes and seconds, e.g. 1m30s, in seconds, or nothing if it isn't one
function seconds() {
    local duration="$1" total=0
    [[ "${duration}" =~ ^([0-9]+h)?([0-9]+m)?([0-9]+s)?$ && -n "${duration}" ]] || return 0
    [[ -z "${BASH_REMATCH[1]}" ]] || total=$((total + ${BASH_REMATCH[1]%h} * 3600))
    [[ -z "${BASH_REMATCH[2]}" ]] || total=$((total + ${BASH_REMATCH[2]%m} * 60))
    [[ -z "${BASH_REMATCH[3]}" ]] || total=$((total + ${BASH_REMATCH[3]%s}))
    echo "${total}"
}

# loki_pattern_timeouts <apps.yaml> <cluster-config.yaml>: on a cluster that isn't kind, the distributed loki chart
# releases with the pattern ingester that don't set loki.loki.pattern_ingester's timeouts above Loki's defaults,
# LOKI_PATTERN_TIMEOUTS
function loki_pattern_timeouts() {
    local apps="$1" kind timeout name default release value
    kind="$(yq -r '.data.kindCluster // "false"' "$2")"
    [[ "${kind}" != "true" ]] || return 0
    for timeout in "${LOKI_PATTERN_TIMEOUTS[@]}"; do
        name="${timeout%%:*}"
        default="${timeout#*:}"
        # shellcheck disable=SC2016 # $app is a yq variable
        while IFS=$'\t' read -r release value; do
            [[ -n "${release}" ]] || continue
            value="$(seconds "${value}")"
            if [[ -z "${value}" ]] || ((value <= default)); then
                fail "${apps}: ${release} doesn't set loki.loki.pattern_ingester.${name} above Loki's default" \
                    "${default}s, the distributors log an error for each push to a slow pattern ingester"
            fi
        done < <(CHART="${LOKI_CHART}" yq -r '
            .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
            select(.chart == strenv(CHART) and .values.mode == "distributed" and
                .values.loki.loki.pattern_ingester.enabled != false) |
            [$app.name + ", release " + .name, (.values.loki.loki.pattern_ingester.'"${name}"' // "" | tostring)] |
            @tsv' "${apps}")
    done
}

# loki_kind_pattern_ingester <apps.yaml> <cluster-config.yaml>: on a kind cluster, the monolithic loki chart releases
# that don't set loki.loki.pattern_ingester.enabled to false
function loki_kind_pattern_ingester() {
    local apps="$1" kind release
    kind="$(yq -r '.data.kindCluster // "false"' "$2")"
    [[ "${kind}" == "true" ]] || return 0
    # shellcheck disable=SC2016 # $app is a yq variable
    while IFS= read -r release; do
        [[ -n "${release}" ]] || continue
        fail "${apps}: ${release} doesn't set loki.loki.pattern_ingester.enabled to false, on a kind cluster the" \
            "patterns fill Loki's memory, issues #273 and #291"
    done < <(CHART="${LOKI_CHART}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select(.chart == strenv(CHART) and (.values.mode // "monolithic") == "monolithic" and
            .values.loki.loki.pattern_ingester.enabled != false) |
        $app.name + ", release " + .name' "${apps}")
}

# otel_gateway_memory <apps.yaml>: the otel gateway chart releases that set goMemLimitPercentage or memoryLimiter with
# GOMEMLIMIT above the memory_limiter's soft limit, limitPercentage - spikeLimitPercentage, or too close to
# KubeContainerMemoryHigh's threshold
function otel_gateway_memory() {
    local apps="$1" release gomem limit spike
    # shellcheck disable=SC2016 # $app is a yq variable
    while IFS=$'\t' read -r release gomem limit spike; do
        [[ -n "${release}" ]] || continue
        if ! [[ "${gomem}" =~ ^[0-9]+$ && "${limit}" =~ ^[0-9]+$ && "${spike}" =~ ^[0-9]+$ ]]; then
            fail "${apps}: ${release}'s goMemLimitPercentage, memoryLimiter.limitPercentage and spikeLimitPercentage," \
                "${gomem}, ${limit} and ${spike}, aren't whole numbers"
        elif ((spike >= limit || limit > 100)); then
            fail "${apps}: ${release}'s memoryLimiter.spikeLimitPercentage ${spike} isn't below its limitPercentage" \
                "${limit}, or that is over 100"
        elif ((gomem > limit - spike)); then
            fail "${apps}: ${release}'s goMemLimitPercentage ${gomem} is above the memory_limiter's soft limit," \
                "limitPercentage ${limit} - spikeLimitPercentage ${spike} = $((limit - spike)), so the Go GC only" \
                "works once data is already refused, set it at or below $((limit - spike)), or 0"
        elif ((gomem > OTEL_GATEWAY_ALERT_PERCENT - OTEL_GATEWAY_ALERT_HEADROOM)); then
            fail "${apps}: ${release}'s goMemLimitPercentage ${gomem} is above" \
                "$((OTEL_GATEWAY_ALERT_PERCENT - OTEL_GATEWAY_ALERT_HEADROOM)), less than" \
                "${OTEL_GATEWAY_ALERT_HEADROOM} below KubeContainerMemoryHigh's ${OTEL_GATEWAY_ALERT_PERCENT}% of the" \
                "memory limit, so the Go GC lets the gateway's heap sit at the alert's threshold, aws-eks-voters#244," \
                "set it at or below $((OTEL_GATEWAY_ALERT_PERCENT - OTEL_GATEWAY_ALERT_HEADROOM)), or 0"
        fi
    done < <(CHART="${OTEL_GATEWAY_CHART}" GOMEM="${OTEL_GATEWAY_DEFAULTS[0]}" LIMIT="${OTEL_GATEWAY_DEFAULTS[1]}" \
        SPIKE="${OTEL_GATEWAY_DEFAULTS[2]}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select((.chart // "") | sub("/$"; "") == strenv(CHART)) |
        select(.values | (has("goMemLimitPercentage") or has("memoryLimiter"))) |
        [$app.name + ", release " + .name,
            (.values.goMemLimitPercentage // strenv(GOMEM) | tostring),
            (.values.memoryLimiter.limitPercentage // strenv(LIMIT) | tostring),
            (.values.memoryLimiter.spikeLimitPercentage // strenv(SPIKE) | tostring)] | @tsv' "${apps}")
}

# mimir_memory <apps.yaml>: the monolithic mimir chart releases whose GOMEMLIMIT, monolithic.goMemLimitPercentage,
# isn't a whole number or is too close to KubeContainerMemoryHigh's threshold, as a percentage of the memory limit or
# in MiB, for the page cache its working set holds besides its Go memory
function mimir_memory() {
    local apps="$1" release gomem memory limit threshold gomem_mib
    local max=$((OTEL_GATEWAY_ALERT_PERCENT - OTEL_GATEWAY_ALERT_HEADROOM))
    # shellcheck disable=SC2016 # $app is a yq variable
    while IFS=$'\t' read -r release gomem memory; do
        [[ -n "${release}" ]] || continue
        if ! [[ "${gomem}" =~ ^[0-9]+$ ]]; then
            fail "${apps}: ${release}'s monolithic.goMemLimitPercentage ${gomem} isn't a whole number"
        elif ((gomem > max)); then
            fail "${apps}: ${release}'s monolithic.goMemLimitPercentage ${gomem} is above ${max}, less than" \
                "${OTEL_GATEWAY_ALERT_HEADROOM} below KubeContainerMemoryHigh's ${OTEL_GATEWAY_ALERT_PERCENT}% of the" \
                "memory limit, so the Go GC lets Mimir's heap sit above the alert's threshold, aws-eks-voters#281," \
                "set it at or below ${max}, or 0"
        elif ((gomem > 0)); then
            limit="$(mebibytes "${memory}")"
            if [[ -z "${limit}" ]]; then
                fail "${apps}: ${release}'s monolithic.resources.limits.memory ${memory} isn't a quantity"
                continue
            fi
            threshold=$((limit * OTEL_GATEWAY_ALERT_PERCENT / 100))
            gomem_mib=$((limit * gomem / 100))
            if ((threshold - gomem_mib < MIMIR_ALERT_HEADROOM_MIB)); then
                fail "${apps}: ${release}'s GOMEMLIMIT, ${gomem}% of its ${memory} memory limit, ${gomem_mib}MiB, is" \
                    "less than ${MIMIR_ALERT_HEADROOM_MIB}MiB below KubeContainerMemoryHigh's threshold," \
                    "${threshold}MiB, and Mimir's working set holds its page cache as well as its Go memory, so it" \
                    "fires the alert, aws-eks-voters#368, raise the limit or lower monolithic.goMemLimitPercentage"
            fi
        fi
    done < <(CHART="${MIMIR_CHART}" GOMEM="${MIMIR_GOMEMLIMIT_DEFAULT}" MEMORY="${MIMIR_MEMORY_LIMIT_DEFAULT}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select((.chart // "") | sub("/$"; "") == strenv(CHART)) | select((.values.mode // "") == "monolithic") |
        [$app.name + ", release " + .name, (.values.monolithic.goMemLimitPercentage // strenv(GOMEM) | tostring),
            (.values.monolithic.resources.limits.memory // strenv(MEMORY) | tostring)] |
        @tsv' "${apps}")
}

# tempo_memory <apps.yaml>: the tempo chart releases whose GOMEMLIMIT, goMemLimitPercentage, isn't a whole number or
# is too close to KubeContainerMemoryHigh's threshold, as for Mimir
function tempo_memory() {
    local apps="$1" release gomem max=$((OTEL_GATEWAY_ALERT_PERCENT - OTEL_GATEWAY_ALERT_HEADROOM))
    # shellcheck disable=SC2016 # $app is a yq variable
    while IFS=$'\t' read -r release gomem; do
        [[ -n "${release}" ]] || continue
        if ! [[ "${gomem}" =~ ^[0-9]+$ ]]; then
            fail "${apps}: ${release}'s goMemLimitPercentage ${gomem} isn't a whole number"
        elif ((gomem > max)); then
            fail "${apps}: ${release}'s goMemLimitPercentage ${gomem} is above ${max}, less than" \
                "${OTEL_GATEWAY_ALERT_HEADROOM} below KubeContainerMemoryHigh's ${OTEL_GATEWAY_ALERT_PERCENT}% of the" \
                "memory limit, so the Go GC lets Tempo's heap sit above the alert's threshold, as Mimir's did," \
                "aws-eks-voters#281, set it at or below ${max}, or 0"
        fi
    done < <(CHART="${TEMPO_CHART}" GOMEM="${TEMPO_GOMEMLIMIT_DEFAULT}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select((.chart // "") | sub("/$"; "") == strenv(CHART)) |
        [$app.name + ", release " + .name, (.values.goMemLimitPercentage // strenv(GOMEM) | tostring)] | @tsv' "${apps}")
}

# url_namespace <URL>: the namespace of an in-cluster service's URL, http://<service>.<namespace>.svc..., empty for
# any other URL
function url_namespace() {
    if [[ "$1" =~ ^https?://[a-z0-9-]+\.([a-z0-9-]+)\.svc([.:/]|$) ]]; then
        echo "${BASH_REMATCH[1]}"
    fi
}

# tracing <apps.yaml>: a pc-dae-voters/voters app's config.votersTracing is a string, which the voters manifests read
# from the app's config ConfigMap, app-vars-<app>, "true" or "false", and with "true" the traces have somewhere to go:
# the app's votersOtelEndpoint, by default the gateway-collector Service in otel, is in the namespace of an app with an
# otel gateway chart release, every otel gateway release sends traces to Tempo, targets.tempo.enabled, at a tempo chart
# release's namespace, and every grafana chart release has the Tempo data source, datasources.tempo.enabled, at the
# same, issue #321
function tracing() {
    local apps="$1" app tag value endpoint namespace release enabled url tempo_namespaces gateway_namespaces
    tempo_namespaces=" $(CHART="${TEMPO_CHART}" yq -r '[.spec.defaultValues.apps // [] | .[] |
        select([(.releases // [])[] | select((.chart // "") | sub("/$"; "") == strenv(CHART))] | length > 0) |
        .namespace] | unique | join(" ")' "${apps}") "
    gateway_namespaces=" $(CHART="${OTEL_GATEWAY_CHART}" yq -r '[.spec.defaultValues.apps // [] | .[] |
        select([(.releases // [])[] | select((.chart // "") | sub("/$"; "") == strenv(CHART))] | length > 0) |
        .namespace] | unique | join(" ")' "${apps}") "
    local traced=false
    while IFS=$'\t' read -r app tag value endpoint; do
        [[ -n "${app}" ]] || continue
        if [[ "${tag}" != "!!str" || ! "${value}" =~ ^(true|false)$ ]]; then
            fail "${apps}: ${app}'s config.votersTracing ${value} isn't the string \"true\" or \"false\", the voters" \
                "manifests read it from the app's config ConfigMap, app-vars-${app}"
            continue
        fi
        [[ "${value}" == "true" ]] || continue
        traced=true
        namespace="$(url_namespace "${endpoint}")"
        if [[ -z "${namespace}" || "${gateway_namespaces}" != *" ${namespace} "* ]]; then
            fail "${apps}: ${app} sets votersTracing \"true\", but its votersOtelEndpoint ${endpoint} isn't in the" \
                "namespace of an app with an otel gateway release, ${OTEL_GATEWAY_CHART}"
        fi
    done < <(DEFAULT="${VOTERS_OTEL_ENDPOINT_DEFAULT}" yq -r '.spec.defaultValues.apps // [] | .[] |
        select(.source.sourceGitHubOrg == "pc-dae-voters" and .source.sourceGitHubRepo == "voters") |
        select(.config | has("votersTracing")) |
        [.name, (.config.votersTracing | tag), (.config.votersTracing | tostring),
            (.config.votersOtelEndpoint // strenv(DEFAULT) | tostring)] | @tsv' "${apps}")
    [[ "${traced}" == "true" ]] || return 0

    if [[ "${tempo_namespaces}" == "  " ]]; then
        fail "${apps}: a voters app sets votersTracing \"true\", but no app has a tempo chart release, ${TEMPO_CHART}"
    fi
    # shellcheck disable=SC2016 # $app is a yq variable
    while IFS=$'\t' read -r release enabled url; do
        [[ -n "${release}" ]] || continue
        if [[ "${enabled}" != "true" ]]; then
            fail "${apps}: a voters app sets votersTracing \"true\", but ${release} doesn't set" \
                "targets.tempo.enabled: true, so the gateway has no traces receiver"
        elif namespace="$(url_namespace "${url}")"; [[ -z "${namespace}" || "${tempo_namespaces}" != *" ${namespace} "* ]]; then
            fail "${apps}: ${release}'s targets.tempo.endpoint ${url} isn't in a tempo app's namespace"
        fi
    done < <(CHART="${OTEL_GATEWAY_CHART}" DEFAULT="${OTEL_GATEWAY_TEMPO_ENDPOINT_DEFAULT}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select((.chart // "") | sub("/$"; "") == strenv(CHART)) |
        [$app.name + ", release " + .name, (.values.targets.tempo.enabled // false | tostring),
            (.values.targets.tempo.endpoint // strenv(DEFAULT) | tostring)] | @tsv' "${apps}")
    # shellcheck disable=SC2016 # $app is a yq variable
    while IFS=$'\t' read -r release enabled url; do
        [[ -n "${release}" ]] || continue
        if [[ "${enabled}" != "true" ]]; then
            fail "${apps}: a voters app sets votersTracing \"true\", but ${release} doesn't set" \
                "datasources.tempo.enabled: true, so Grafana can't show the traces"
        elif namespace="$(url_namespace "${url}")"; [[ -z "${namespace}" || "${tempo_namespaces}" != *" ${namespace} "* ]]; then
            fail "${apps}: ${release}'s datasources.tempo.url ${url} isn't in a tempo app's namespace"
        fi
    done < <(CHART="${GRAFANA_CHART}" DEFAULT="${GRAFANA_TEMPO_URL_DEFAULT}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select((.chart // "") | sub("/$"; "") == strenv(CHART)) |
        [$app.name + ", release " + .name, (.values.datasources.tempo.enabled // false | tostring),
            (.values.datasources.tempo.url // strenv(DEFAULT) | tostring)] | @tsv' "${apps}")
}

# tempo_rendered_memory <values.yaml> <rendered upstream tempo chart> <description>: the tempo StatefulSet's GOMEMLIMIT
# is goMemLimitPercentage of its memory limit, none for 0 or a limit that isn't in Mi or Gi, as the chart sets it
function tempo_rendered_memory() {
    local gomem memory want got
    gomem="$(yq -r ".goMemLimitPercentage // ${TEMPO_GOMEMLIMIT_DEFAULT}" "$1")"
    memory="$(yq ea -r 'select(.kind == "StatefulSet" and .metadata.name == "tempo") |
        .spec.template.spec.containers[0].resources.limits.memory // ""' "$2" | head -n 1)"
    got="$(yq ea -r 'select(.kind == "StatefulSet" and .metadata.name == "tempo") |
        .spec.template.spec.containers[0].env // [] | .[] | select(.name == "GOMEMLIMIT") | .value' "$2" | head -n 1)"
    if [[ "${gomem}" == "0" || ! "${memory}" =~ ^[0-9]+(Mi|Gi)$ ]]; then
        want=""
    else
        want="$(($(mebibytes "${memory}") * gomem / 100))MiB"
    fi
    [[ "${got}" == "${want}" ]] ||
        fail "$3: Tempo's GOMEMLIMIT ${got:-none} isn't goMemLimitPercentage ${gomem}% of its memory limit" \
            "${memory:-none}, ${want:-none}"
}

# mimir_rendered_storage <values.yaml> <rendered mimir chart> <description>: in monolithic mode, with
# monolithic.storage.storageClass set, the mimir StatefulSet's data volume claim has that storage class
function mimir_rendered_storage() {
    local want got
    [[ "$(yq -r '.mode // ""' "$1")" == "monolithic" ]] || return 0
    want="$(yq -r '.monolithic.storage.storageClass // ""' "$1")"
    [[ -n "${want}" ]] || return 0
    got="$(yq ea -r 'select(.kind == "StatefulSet" and .metadata.name == "mimir") |
        .spec.volumeClaimTemplates[] | select(.metadata.name == "data") | .spec.storageClassName // ""' "$2")"
    [[ "${got}" == "${want}" ]] ||
        fail "$3: Mimir's data volume claim's storage class is ${got:-the default}, not monolithic.storage.storageClass" \
            "${want}"
}

# mimir_rendered_retention <values.yaml> <rendered mimir chart> <description>: in monolithic mode, with
# monolithic.storage.persistentVolumeClaimRetentionPolicy set, the mimir StatefulSet has it, which an observability
# mimir chart older than 0.3.0 ignores
function mimir_rendered_retention() {
    local want got
    [[ "$(yq -r '.mode // ""' "$1")" == "monolithic" ]] || return 0
    want="$(yq -o json -I 0 '.monolithic.storage.persistentVolumeClaimRetentionPolicy // {} | sort_keys(.)' "$1")"
    [[ "${want}" != "{}" ]] || return 0
    got="$(yq ea -o json -I 0 'select(.kind == "StatefulSet" and .metadata.name == "mimir") |
        .spec.persistentVolumeClaimRetentionPolicy // {} | sort_keys(.)' "$2")"
    [[ "${got}" == "${want}" ]] ||
        fail "$3: the mimir StatefulSet's persistentVolumeClaimRetentionPolicy is ${got:-none}, not" \
            "monolithic.storage.persistentVolumeClaimRetentionPolicy ${want}, the observability mimir chart 0.3.0 or" \
            "later renders it"
}

# mimir_rendered_memory <values.yaml> <rendered mimir chart> <description>: in monolithic mode, the mimir
# StatefulSet's GOMEMLIMIT is monolithic.goMemLimitPercentage of its memory limit, none for 0
function mimir_rendered_memory() {
    local gomem memory want got
    [[ "$(yq -r '.mode // ""' "$1")" == "monolithic" ]] || return 0
    gomem="$(yq -r ".monolithic.goMemLimitPercentage // ${MIMIR_GOMEMLIMIT_DEFAULT}" "$1")"
    memory="$(yq ea -r 'select(.kind == "StatefulSet" and .metadata.name == "mimir") |
        .spec.template.spec.containers[0].resources.limits.memory // ""' "$2" | head -n 1)"
    got="$(yq ea -r 'select(.kind == "StatefulSet" and .metadata.name == "mimir") |
        .spec.template.spec.containers[0].env // [] | .[] | select(.name == "GOMEMLIMIT") | .value' "$2" | head -n 1)"
    if [[ "${gomem}" == "0" || -z "${memory}" ]]; then
        want=""
    else
        want="$(($(mebibytes "${memory}") * gomem / 100))MiB"
    fi
    [[ "${got}" == "${want}" ]] ||
        fail "$3: Mimir's GOMEMLIMIT ${got:-none} isn't monolithic.goMemLimitPercentage ${gomem}% of its memory" \
            "limit ${memory:-none}, ${want:-none}"
}

# otel_gateway_pprof <apps.yaml>: the otel gateway chart releases that turn on the pprof extension with an endpoint
# that isn't on the loopback interface
function otel_gateway_pprof() {
    local apps="$1" release endpoint
    # shellcheck disable=SC2016 # $app is a yq variable
    while IFS=$'\t' read -r release endpoint; do
        [[ -n "${release}" ]] || continue
        [[ "${endpoint}" =~ ^(localhost|127\.0\.0\.1):[0-9]+$ ]] ||
            fail "${apps}: ${release}'s pprof.endpoint ${endpoint:-empty} isn't on the loopback interface," \
                "localhost:<port> or 127.0.0.1:<port>, the profiles aren't authenticated"
    done < <(CHART="${OTEL_GATEWAY_CHART}" PPROF="${OTEL_GATEWAY_PPROF_ENDPOINT}" yq -r '
        .spec.defaultValues.apps // [] | .[] | . as $app | .releases // [] | .[] |
        select((.chart // "") | sub("/$"; "") == strenv(CHART)) | select(.values.pprof.enabled == true) |
        [$app.name + ", release " + .name, (.values.pprof.endpoint // strenv(PPROF) | tostring)] | @tsv' "${apps}")
}

# otel_gateway_rendered_pprof <values.yaml> <rendered gateway chart> <description>: when the values turn on pprof, the
# gateway-collector ConfigMap's pprof extension listens on the values' endpoint, the chart's default if none
function otel_gateway_rendered_pprof() {
    local want got
    [[ "$(yq '.pprof.enabled == true' "$1")" == "true" ]] || return 0
    want="$(PPROF="${OTEL_GATEWAY_PPROF_ENDPOINT}" yq -r '.pprof.endpoint // strenv(PPROF)' "$1")"
    got="$(yq ea -r 'select(.kind == "ConfigMap" and .metadata.name == "gateway-collector") | .data | to_entries |
        .[0].value // ""' "$2" | yq -r '.extensions.pprof.endpoint // ""')"
    [[ "${got}" == "${want}" ]] ||
        fail "$3: the gateway config's pprof extension endpoint ${got:-none} isn't pprof.endpoint ${want}"
}

# otel_gateway_rendered_memory <values.yaml> <rendered gateway chart> <description>: when the values set
# goMemLimitPercentage or memoryLimiter, the gateway StatefulSet's GOMEMLIMIT is goMemLimitPercentage of its memory
# limit, none for 0, and the gateway-collector ConfigMap's memory_limiter has the values' percentages
function otel_gateway_rendered_memory() {
    local gomem limit spike memory want got config
    [[ "$(yq 'has("goMemLimitPercentage") or has("memoryLimiter")' "$1")" == "true" ]] || return 0
    gomem="$(yq -r ".goMemLimitPercentage // ${OTEL_GATEWAY_DEFAULTS[0]}" "$1")"
    limit="$(yq -r ".memoryLimiter.limitPercentage // ${OTEL_GATEWAY_DEFAULTS[1]}" "$1")"
    spike="$(yq -r ".memoryLimiter.spikeLimitPercentage // ${OTEL_GATEWAY_DEFAULTS[2]}" "$1")"
    memory="$(yq ea -r 'select(.kind == "StatefulSet") | .spec.template.spec.containers[0].resources.limits.memory // ""' \
        "$2" | head -n 1)"
    got="$(yq ea -r 'select(.kind == "StatefulSet") | .spec.template.spec.containers[0].env // [] | .[] |
        select(.name == "GOMEMLIMIT") | .value' "$2" | head -n 1)"
    if [[ "${gomem}" == "0" ]]; then
        want=""
    else
        want="$(($(mebibytes "${memory}") * gomem / 100))MiB"
    fi
    [[ "${got}" == "${want}" ]] ||
        fail "$3: the gateway's GOMEMLIMIT ${got:-none} isn't goMemLimitPercentage ${gomem}% of its memory limit" \
            "${memory:-none}, ${want:-none}"
    config="$(yq ea -r 'select(.kind == "ConfigMap" and .metadata.name == "gateway-collector") | .data | to_entries |
        .[0].value // ""' "$2")"
    got="$(yq -r '[.processors.memory_limiter.limit_percentage, .processors.memory_limiter.spike_limit_percentage] |
        map(tostring) | join(" ")' <<<"${config}")"
    [[ "${got}" == "${limit} ${spike}" ]] ||
        fail "$3: the gateway config's memory_limiter percentages ${got} aren't memoryLimiter's ${limit} ${spike}"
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

# variables <apps.yaml> <app index> <cluster-config.yaml> <output JSON file>: Flux's variables, the cluster's
# cluster-config, the app's config and its namespace
function variables() {
    local apps="$1" app_index="$2" cluster_config="$3" out="$4" namespace
    namespace="$(yq -r ".spec.defaultValues.apps[${app_index}].namespace" "${apps}")"
    yq -o json '.data // {}' "${cluster_config}" > "${out}.cluster-config"
    yq -o json ".spec.defaultValues.apps[${app_index}].config // {}" "${apps}" > "${out}.config"
    jq -s --arg namespace "${namespace}" '.[0] * .[1] * {"nameSpace": $namespace}' \
        "${out}.cluster-config" "${out}.config" > "${out}"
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

    variables "${apps}" "${app_index}" "${cluster_config}" "${dir}/variables.json"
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

    # The runner container has the resources the values set
    local want got
    want="$(yq -o json -I 0 '.runner.resources // {}' "${dir}/values.yaml")"
    if [[ "${want}" != "{}" ]]; then
        got="$(yq -o json -I 0 '.spec.containers[] | select(.name == "runner") | .resources // {}' "${dir}/pod.yaml")"
        [[ "$(jq -S . <<<"${got}")" == "$(jq -S . <<<"${want}")" ]] ||
            fail "${apps}: ${app}, release ${name}: the runner container's resources ${got} aren't runner.resources ${want}"
    fi

    # The listener container has the requests the values set, and on a cluster that isn't kind requests no more than
    # LISTENER_MAX_CPU_MILLICORES, whatever the chart's defaults
    local listener_cpu
    want="$(yq -o json -I 0 '.listener.resources.requests // {}' "${dir}/values.yaml")"
    got="$(yq ea -o json -I 0 '[select(.kind == "AutoscalingRunnerSet") | .spec.listenerTemplate.spec.containers[] |
        select(.name == "listener") | .resources.requests] | .[0] // {}' "${dir}/upstream.yaml")"
    [[ "$(jq --argjson want "${want}" 'contains($want)' <<<"${got}")" == "true" ]] ||
        fail "${apps}: ${app}, release ${name}: the listener container's requests ${got} aren't" \
            "listener.resources.requests ${want}"
    if [[ "$(yq -r '.data.kindCluster // "false"' "${cluster_config}")" != "true" ]]; then
        listener_cpu="$(millicores "$(jq -r '.cpu // ""' <<<"${got}")")"
        [[ -n "${listener_cpu}" && "${listener_cpu}" -le "${LISTENER_MAX_CPU_MILLICORES}" ]] ||
            fail "${apps}: ${app}, release ${name}: the listener container requests $(jq -c '.cpu' <<<"${got}") CPU," \
                "none or more than ${LISTENER_MAX_CPU_MILLICORES}m"
    fi

    # On any cluster, the runner container doesn't print the runner's diagnostic log to stdout
    local stdout_log
    stdout_log="$(yq -r '[.spec.containers[] | select(.name == "runner") | .env // [] | .[] |
        select(.name == "ACTIONS_RUNNER_PRINT_LOG_TO_STDOUT") | .value // ""] | .[0] // ""' "${dir}/pod.yaml")"
    [[ "${stdout_log}" == "0" || "${stdout_log}" == "false" ]] ||
        fail "${apps}: ${app}, release ${name}: the runner container's ACTIONS_RUNNER_PRINT_LOG_TO_STDOUT is" \
            "\"${stdout_log}\", not \"0\" or \"false\""

    # A release with BuildKit has the buildkit container
    if [[ "$(yq -r '.runner.buildkit.enabled // false' "${dir}/values.yaml")" == "true" ]]; then
        [[ -n "$(yq -r '[(.spec.initContainers // []), (.spec.containers // [])] | flatten | .[] |
            select(.name == "buildkit") | .name' "${dir}/pod.yaml" | head -n 1)" ]] ||
            fail "${apps}: ${app}, release ${name}: runner.buildkit.enabled, but the runner pod has no buildkit container"
    fi

    # A release with runner.priorityClass.create has its PriorityClass, and the runner pod its priorityClassName, once
    # the chart declares runner.priorityClass, pc-dae-gitops/mac-k8s#155
    if [[ "$(yq -r '.runner.priorityClass.create // false' "${dir}/values.yaml")" == "true" ]]; then
        if [[ "$(yq -r '.runner | has("priorityClass")' "${chart}/values.yaml")" != "true" ]]; then
            echo "    The arc-runners chart at ${MAC_K8S_DIR:-${MAC_K8S_REF}} has no runner.priorityClass yet," \
                "pc-dae-gitops/mac-k8s#155, not checking the PriorityClass"
        else
            local priority_class
            priority_class="$(yq -r 'select(.kind == "PriorityClass") | .metadata.name' "${dir}/wrapper.yaml")"
            [[ -n "${priority_class}" ]] ||
                fail "${apps}: ${app}, release ${name}: runner.priorityClass.create, but no PriorityClass"
            [[ -n "${priority_class}" &&
                "$(yq -r '.spec.priorityClassName // ""' "${dir}/pod.yaml")" == "${priority_class}" ]] ||
                fail "${apps}: ${app}, release ${name}: the runner pod's priorityClassName isn't the release's" \
                    "PriorityClass, ${priority_class:-none}"
        fi
    fi

    # On a cluster that isn't kind, a release with BuildKit limits its container to BUILDKIT_MAX_CPU_MILLICORES
    if [[ "$(yq -r '.runner.buildkit.enabled // false' "${dir}/values.yaml")" == "true" &&
        "$(yq -r '.data.kindCluster // "false"' "${cluster_config}")" != "true" ]]; then
        local buildkit_cpu
        buildkit_cpu="$(yq -r '[.spec.initContainers // [] | .[] | select(.name == "buildkit") |
            .resources.limits.cpu // ""] | .[0] // ""' "${dir}/pod.yaml")"
        buildkit_cpu="$(millicores "${buildkit_cpu}")"
        [[ -n "${buildkit_cpu}" && "${buildkit_cpu}" -le "${BUILDKIT_MAX_CPU_MILLICORES}" ]] ||
            fail "${apps}: ${app}, release ${name}: the buildkit container has no CPU limit, or more than" \
                "${BUILDKIT_MAX_CPU_MILLICORES}m"
    fi

    # A release with the cache has its hostPath volume, the init container that gives it to the runner's user, and the
    # tools' environment variables
    if [[ "$(yq -r '.runner.cache.enabled // false' "${dir}/values.yaml")" == "true" ]]; then
        local scale_set path
        scale_set="$(yq -r '.runnerScaleSetName' "${dir}/values.yaml")"
        path="/var/local-path-provisioner/arc-runner-cache/${namespace}/${scale_set}"
        [[ "$(yq -r '.spec.volumes[] | select(.name == "cache") | .hostPath.path // ""' "${dir}/pod.yaml")" == "${path}" ]] ||
            fail "${apps}: ${app}, release ${name}: the runner pod has no cache hostPath volume at ${path}"
        [[ -n "$(yq -r '.spec.initContainers[] | select(.name == "cache-permissions") | .name' "${dir}/pod.yaml")" ]] ||
            fail "${apps}: ${app}, release ${name}: the runner pod has no cache-permissions init container"
        [[ -n "$(yq -r '.spec.containers[] | select(.name == "runner") | .env[] | select(.name == "GOMODCACHE") | .value' \
            "${dir}/pod.yaml")" ]] ||
            fail "${apps}: ${app}, release ${name}: the runner container has no GOMODCACHE for the cache"
    fi

    # A release with targetReader mounts the target's credentials and kubeconfig as files, read only, and points the AWS
    # CLI and TARGET_KUBECONFIG at them, with no AWS key in the environment
    if [[ "$(yq -r '.targetReader.enabled // false' "${dir}/values.yaml")" == "true" ]]; then
        local mount env_name
        [[ -n "$(yq -r '.spec.volumes[] | select(.name == "claude-agent-target") | .secret.secretName // ""' \
            "${dir}/pod.yaml")" ]] ||
            fail "${apps}: ${app}, release ${name}: the runner pod has no claude-agent-target secret volume"
        mount="$(yq -r '.spec.containers[] | select(.name == "runner") | .volumeMounts[] |
            select(.name == "claude-agent-target") | .readOnly // false' "${dir}/pod.yaml")"
        [[ "${mount}" == "true" ]] ||
            fail "${apps}: ${app}, release ${name}: the runner container doesn't mount claude-agent-target read only"
        for env_name in AWS_SHARED_CREDENTIALS_FILE AWS_CONFIG_FILE TARGET_KUBECONFIG; do
            [[ -n "$(ENV_NAME="${env_name}" yq -r '.spec.containers[] | select(.name == "runner") | .env[] |
                select(.name == strenv(ENV_NAME)) | .value' "${dir}/pod.yaml")" ]] ||
                fail "${apps}: ${app}, release ${name}: the runner container has no ${env_name} for targetReader"
        done
        [[ -z "$(yq -r '.spec.containers[] | select(.name == "runner") | .env[] |
            select(.name == "AWS_ACCESS_KEY_ID" or .name == "AWS_SECRET_ACCESS_KEY" or .name == "AWS_SESSION_TOKEN") |
            .name' "${dir}/pod.yaml")" ]] ||
            fail "${apps}: ${app}, release ${name}: the runner container has an AWS key in its environment"
    fi

    # A Claude agent runner set's runner container has the New Relic key's secret and region, and, when the values set
    # them, Grafana's URL and Viewer token, and the CA file it names is mounted
    if [[ "${app}" == claude-* ]]; then
        local grafana_url ca_file nr_region
        [[ -n "$(yq -r '.spec.containers[] | select(.name == "runner") | .envFrom // [] | .[] |
            select(.secretRef.name == "claude-newrelic-api-key") | .secretRef.name' "${dir}/pod.yaml")" ]] ||
            fail "${apps}: ${app}, release ${name}: the runner container doesn't get the claude-newrelic-api-key secret"
        nr_region="$(yq -r '[.spec.containers[] | select(.name == "runner") | .env // [] | .[] |
            select(.name == "CLAUDE_AGENT_NEWRELIC_REGION") | .value] | .[0] // ""' "${dir}/pod.yaml")"
        [[ "${nr_region}" == "US" || "${nr_region}" == "EU" ]] ||
            fail "${apps}: ${app}, release ${name}: the runner container has no CLAUDE_AGENT_NEWRELIC_REGION"
        grafana_url="$(yq -r '[.runner.extraEnv // [] | .[] | select(.name == "CLAUDE_AGENT_GRAFANA_URL") | .value] |
            .[0] // ""' "${dir}/values.yaml")"
        [[ -z "${grafana_url}" ]] || [[ "$(yq -r '[.spec.containers[] | select(.name == "runner") | .env // [] | .[] |
            select(.name == "CLAUDE_AGENT_GRAFANA_URL") | .value] | .[0] // ""' "${dir}/pod.yaml")" == "${grafana_url}" ]] ||
            fail "${apps}: ${app}, release ${name}: the runner container has no CLAUDE_AGENT_GRAFANA_URL"
        [[ -z "${grafana_url}" ]] || [[ -n "$(yq -r '.spec.containers[] | select(.name == "runner") | .envFrom // [] | .[] |
            select(.secretRef.name == "claude-grafana-viewer-token") | .secretRef.name' "${dir}/pod.yaml")" ]] ||
            fail "${apps}: ${app}, release ${name}: the runner container doesn't get the claude-grafana-viewer-token secret"
        ca_file="$(yq -r '[.runner.extraEnv // [] | .[] | select(.name == "CLAUDE_AGENT_GRAFANA_CA_FILE") | .value] |
            .[0] // ""' "${dir}/values.yaml")"
        if [[ -n "${ca_file}" ]]; then
            [[ -n "$(CA_FILE="${ca_file}" yq -r '.spec.containers[] | select(.name == "runner") | .volumeMounts // [] |
                .[] | select(.mountPath == strenv(CA_FILE)) | .name' "${dir}/pod.yaml")" ]] ||
                fail "${apps}: ${app}, release ${name}: nothing is mounted at CLAUDE_AGENT_GRAFANA_CA_FILE, ${ca_file}"
        fi
    fi

    # A release with the session store has its URL in the runner container and its token mounted
    if [[ "$(yq -r '.sessionStore.enabled // false' "${dir}/values.yaml")" == "true" ]]; then
        local store_url mount_path
        store_url="$(yq -r '.sessionStore.url // ""' "${dir}/values.yaml")"
        mount_path="$(yq -r ".sessionStore.mountPath // \"${SESSION_STORE_MOUNT_PATH}\"" "${dir}/values.yaml")"
        [[ "$(yq -r '[.spec.containers[] | select(.name == "runner") | .env // [] | .[] |
            select(.name == "CLAUDE_AGENT_SESSION_STORE_URL") | .value] | .[0] // ""' "${dir}/pod.yaml")" == "${store_url}" ]] ||
            fail "${apps}: ${app}, release ${name}: the runner container's CLAUDE_AGENT_SESSION_STORE_URL isn't" \
                "sessionStore.url, ${store_url}"
        [[ -n "$(MOUNT="${mount_path}" yq -r '.spec.containers[] | select(.name == "runner") | .volumeMounts // [] |
            .[] | select(.mountPath == strenv(MOUNT)) | .name' "${dir}/pod.yaml")" ]] ||
            fail "${apps}: ${app}, release ${name}: the session store's token isn't mounted at ${mount_path}"
    fi
}

# source_repo <server> <org> <repository> <branch>: clones an app's source repository once, prints its directory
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

# source_release <apps.yaml> <app index> <release index> <cluster-config.yaml>: a chart in the app's source repository
function source_release() {
    local apps="$1" app_index="$2" release_index="$3" cluster_config="$4"
    local app name namespace chart dir repo server org repository branch cluster_type
    local prefix=".spec.defaultValues.apps[${app_index}]"
    app="$(yq -r "${prefix}.name" "${apps}")"
    namespace="$(yq -r "${prefix}.namespace" "${apps}")"
    name="$(yq -r "${prefix}.releases[${release_index}].name" "${apps}")"
    chart="$(yq -r "${prefix}.releases[${release_index}].chart" "${apps}")"
    server="$(yq -r "${prefix}.source.sourceGitServer // \"github.com\"" "${apps}")"
    org="$(yq -r "${prefix}.source.sourceGitHubOrg" "${apps}")"
    repository="$(yq -r "${prefix}.source.sourceGitHubRepo // \"\"" "${apps}")"
    branch="$(yq -r "${prefix}.source.sourceBranch // \"main\"" "${apps}")"
    # No sourceGitHubRepo: the apps ResourceSet's default source, mac-k8s, read from MAC_K8S_DIR or cloned at MAC_K8S_REF
    local default_source=false
    if [[ -z "${repository}" ]]; then
        default_source=true org="pc-dae-gitops" repository="mac-k8s" branch="${MAC_K8S_REF}"
    fi
    dir="${work}/${app}-${name}"
    mkdir -p "${dir}"
    echo "--- ${apps}: ${app}, release ${name}, ${org}/${repository} ${branch} ${chart}"

    variables "${apps}" "${app_index}" "${cluster_config}" "${dir}/variables.json"
    yq "${prefix}.releases[${release_index}].values // {}" "${apps}" > "${dir}/raw-values.yaml"
    if ! substitute "${dir}/variables.json" < "${dir}/raw-values.yaml" > "${dir}/values.yaml"; then
        fail "${apps}: ${app}, release ${name}: substituting its values"
        return
    fi

    # In-cluster service URLs must be in one of the cluster's apps' namespaces
    local url url_namespace
    while read -r url; do
        [[ -n "${url}" ]] || continue
        url_namespace="$(sed -E 's#^https?://[^./]+\.([^./]+)\.svc.*#\1#' <<<"${url}")"
        if ! yq -e ".spec.defaultValues.apps[] | select(.namespace == \"${url_namespace}\")" "${apps}" >/dev/null; then
            fail "${apps}: ${app}, release ${name}: ${url} is in namespace ${url_namespace}, which has no app"
        fi
    done < <(grep -oE 'https?://[a-z0-9-]+\.[a-z0-9-]+\.svc[^" ]*' "${dir}/values.yaml" | sort -u || true)

    if [[ "${default_source}" == "true" ]]; then
        repo="$(mac_k8s)"
    elif ! repo="$(source_repo "${server}" "${org}" "${repository}" "${branch}")"; then
        repo=""
    fi
    if [[ -z "${repo}" || ! -d "${repo}/${chart#./}" ]]; then
        fail "${apps}: ${app}, release ${name}: no chart ${chart} in ${org}/${repository} ${branch}"
        return
    fi
    if ! helm dependency build "${repo}/${chart#./}" > "${dir}/dependency.log" 2>&1; then
        cat "${dir}/dependency.log" >&2
        fail "${apps}: ${app}, release ${name}: helm dependency build of ${chart}"
        return
    fi

    # The valuesFiles, then clusterType and the release's values, as the HelmRelease merges them
    local values_args=() values_file
    while read -r values_file; do
        [[ -n "${values_file}" ]] || continue
        values_file="$(substitute "${dir}/variables.json" <<<"${values_file}")"
        # The HelmRelease ignores missing values files
        [[ -f "${repo}/${values_file#./}" ]] && values_args+=(-f "${repo}/${values_file#./}")
    done < <(yq -r "${prefix}.releases[${release_index}].valuesFiles // [] | .[]" "${apps}")
    cluster_type="$(yq -r '.data.clusterType // ""' "${cluster_config}")"
    if [[ -n "${cluster_type}" ]]; then
        values_args+=(--set-string "clusterType=${cluster_type}")
    fi
    values_args+=(-f "${dir}/values.yaml")
    if ! helm template "${name}" "${repo}/${chart#./}" --namespace "${namespace}" --kube-version "${KUBERNETES_VERSION}" \
        "${values_args[@]}" > "${dir}/chart.yaml"; then
        fail "${apps}: ${app}, release ${name}: helm template of ${chart}"
        return
    fi
    kubeconform_check "${dir}/chart.yaml" || fail "${apps}: ${app}, release ${name}: ${chart}'s resources"
    if [[ "${chart%/}" == "${OTEL_GATEWAY_CHART}" ]]; then
        otel_gateway_rendered_memory "${dir}/values.yaml" "${dir}/chart.yaml" "${apps}: ${app}, release ${name}"
        otel_gateway_rendered_pprof "${dir}/values.yaml" "${dir}/chart.yaml" "${apps}: ${app}, release ${name}"
    fi
    if [[ "${chart%/}" == "${MIMIR_CHART}" ]]; then
        mimir_rendered_monolithic "${dir}/values.yaml" "${dir}/chart.yaml" "${apps}: ${app}, release ${name}"
        mimir_rendered_memory "${dir}/values.yaml" "${dir}/chart.yaml" "${apps}: ${app}, release ${name}"
        mimir_rendered_storage "${dir}/values.yaml" "${dir}/chart.yaml" "${apps}: ${app}, release ${name}"
        mimir_rendered_retention "${dir}/values.yaml" "${dir}/chart.yaml" "${apps}: ${app}, release ${name}"
    fi

    # The upstream charts the release's HelmReleases install, rendered with their values as Flux would. The resources
    # of operators' CRDs, e.g. the VMSingle, may have no published schema, so missing schemas are skipped
    local hr hr_count url_repo upstream version upstream_dir
    hr_count="$(yq ea '[select(.kind == "HelmRelease")] | length' "${dir}/chart.yaml")"
    for ((hr = 0; hr < hr_count; hr++)); do
        yq ea "[select(.kind == \"HelmRelease\")] | .[${hr}]" "${dir}/chart.yaml" > "${dir}/hr-${hr}.yaml"
        [[ "$(yq -r '.spec.chart.spec.sourceRef.kind' "${dir}/hr-${hr}.yaml")" == "HelmRepository" ]] || continue
        upstream="$(yq -r '.spec.chart.spec.chart' "${dir}/hr-${hr}.yaml")"
        version="$(yq -r '.spec.chart.spec.version' "${dir}/hr-${hr}.yaml")"
        url_repo="$(yq ea "select(.kind == \"HelmRepository\" and .metadata.name == \"$(yq -r '.spec.chart.spec.sourceRef.name' "${dir}/hr-${hr}.yaml")\") | .spec.url" "${dir}/chart.yaml")"
        if [[ -z "${url_repo}" ]]; then
            fail "${apps}: ${app}, release ${name}: no HelmRepository for ${upstream}"
            continue
        fi
        if [[ "${url_repo}" == oci://* ]]; then
            upstream_dir="$(upstream_chart "${url_repo}" "${upstream}" "${version}")" || {
                fail "${apps}: ${app}, release ${name}: pulling ${url_repo}/${upstream} ${version}"
                continue
            }
        else
            upstream_dir="${work}/upstream/${upstream}-${version}/${upstream}"
            if [[ ! -d "${upstream_dir}" ]] && ! helm pull "${upstream}" --repo "${url_repo}" --version "${version}" \
                --untar --untardir "${work}/upstream/${upstream}-${version}" >&2; then
                fail "${apps}: ${app}, release ${name}: pulling ${upstream} ${version} from ${url_repo}"
                continue
            fi
        fi
        yq '.spec.values // {}' "${dir}/hr-${hr}.yaml" > "${dir}/hr-${hr}-values.yaml"
        if ! helm template "$(yq -r '.spec.releaseName // .metadata.name' "${dir}/hr-${hr}.yaml")" "${upstream_dir}" \
            --namespace "${namespace}" --kube-version "${KUBERNETES_VERSION}" -f "${dir}/hr-${hr}-values.yaml" \
            > "${dir}/hr-${hr}-upstream.yaml"; then
            fail "${apps}: ${app}, release ${name}: helm template of ${upstream} ${version}"
            continue
        fi
        kubeconform_check -ignore-missing-schemas "${dir}/hr-${hr}-upstream.yaml" ||
            fail "${apps}: ${app}, release ${name}: ${upstream}'s resources"
        if [[ "${chart%/}" == "${TEMPO_CHART}" && "${upstream}" == "tempo" ]]; then
            tempo_rendered_memory "${dir}/values.yaml" "${dir}/hr-${hr}-upstream.yaml" \
                "${apps}: ${app}, release ${name}"
        fi
        if [[ "${chart}" == "${LOKI_CHART}" && "${upstream}" == "loki" ]]; then
            loki_rendered_requests "${dir}/values.yaml" "${dir}/hr-${hr}-upstream.yaml" \
                "${apps}: ${app}, release ${name}"
            loki_rendered_limits "${dir}/values.yaml" "${dir}/hr-${hr}-upstream.yaml" \
                "${apps}: ${app}, release ${name}"
            loki_rendered_pattern_timeouts "${dir}/values.yaml" "${dir}/hr-${hr}-upstream.yaml" \
                "${apps}: ${app}, release ${name}"
            loki_rendered_pattern_ingester "${dir}/values.yaml" "${dir}/hr-${hr}-upstream.yaml" \
                "${apps}: ${app}, release ${name}"
        fi
    done
}

# loki_rendered_requests <values.yaml> <rendered loki chart> <description>: in distributed mode, each component's
# workload, labelled app.kubernetes.io/component=<component in kebab case>, has the requests its
# scaling.distributed.<component>.resources set, in its first container
function loki_rendered_requests() {
    local component label want got
    [[ "$(yq -r '.mode // ""' "$1")" == "distributed" ]] || return 0
    for component in "${LOKI_COMPONENTS[@]}"; do
        want="$(COMPONENT="${component}" yq -o json -I 0 \
            '.scaling.distributed[strenv(COMPONENT)].resources.requests // {}' "$1")"
        [[ "${want}" != "{}" ]] || continue
        label="$(sed -E 's/([A-Z])/-\L\1/g' <<<"${component}")"
        got="$(LABEL="${label}" yq ea -o json -I 0 '[select((.kind == "Deployment" or .kind == "StatefulSet") and
            .metadata.labels["app.kubernetes.io/component"] == strenv(LABEL)) |
            .spec.template.spec.containers[0].resources.requests] | .[0] // "none"' "$2")"
        [[ "$(jq -S -c . <<<"${got}")" == "$(jq -S -c . <<<"${want}")" ]] ||
            fail "$3: the ${label} workload's requests ${got} aren't" \
                "scaling.distributed.${component}.resources.requests ${want}"
    done
}

# loki_rendered_limits <values.yaml> <rendered loki chart> <description>: the Loki config, the loki ConfigMap's
# config.yaml, has the LOKI_LIMITS the values' loki.loki.limits_config set
function loki_rendered_limits() {
    local limit name want got config
    config="$(yq ea -r 'select(.kind == "ConfigMap" and .metadata.name == "loki") | .data["config.yaml"]' "$2")"
    for limit in "${LOKI_LIMITS[@]}"; do
        name="${limit%%:*}"
        want="$(NAME="${name}" yq -r '.loki.loki.limits_config[strenv(NAME)] // ""' "$1")"
        [[ -n "${want}" ]] || continue
        got="$(NAME="${name}" yq -r '.limits_config[strenv(NAME)] // "none"' <<<"${config}")"
        [[ "${got}" == "${want}" ]] ||
            fail "$3: the Loki config's limits_config.${name} ${got} isn't loki.loki.limits_config.${name} ${want}"
    done
}

# loki_rendered_pattern_timeouts <values.yaml> <rendered loki chart> <description>: the Loki config, the loki ConfigMap's
# config.yaml, has the LOKI_PATTERN_TIMEOUTS the values' loki.loki.pattern_ingester set
function loki_rendered_pattern_timeouts() {
    local timeout name want got config
    config="$(yq ea -r 'select(.kind == "ConfigMap" and .metadata.name == "loki") | .data["config.yaml"]' "$2")"
    for timeout in "${LOKI_PATTERN_TIMEOUTS[@]}"; do
        name="${timeout%%:*}"
        want="$(yq -r ".loki.loki.pattern_ingester.${name} // \"\"" "$1")"
        [[ -n "${want}" ]] || continue
        got="$(yq -r ".pattern_ingester.${name} // \"none\"" <<<"${config}")"
        [[ "${got}" == "${want}" ]] ||
            fail "$3: the Loki config's pattern_ingester.${name} ${got} isn't loki.loki.pattern_ingester.${name} ${want}"
    done
}

# loki_rendered_pattern_ingester <values.yaml> <rendered loki chart> <description>: the Loki config, the loki ConfigMap's
# config.yaml, has the pattern_ingester.enabled the values' loki.loki.pattern_ingester set
function loki_rendered_pattern_ingester() {
    local want got config
    config="$(yq ea -r 'select(.kind == "ConfigMap" and .metadata.name == "loki") | .data["config.yaml"]' "$2")"
    # tostring, not //, which takes false as missing
    want="$(yq -r '.loki.loki.pattern_ingester.enabled | tostring' "$1")"
    [[ "${want}" != "null" ]] || return 0
    got="$(yq -r '.pattern_ingester.enabled | tostring' <<<"${config}")"
    [[ "${got}" == "${want}" ]] ||
        fail "$3: the Loki config's pattern_ingester.enabled ${got} isn't loki.loki.pattern_ingester.enabled ${want}"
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
    deploy_hooks "${apps}"
    otel_gateway_memory "${apps}"
    otel_gateway_pprof "${apps}"
    mimir_memory "${apps}"
    tempo_memory "${apps}"
    tracing "${apps}"
    cluster_config="$(dirname "$(dirname "$(dirname "${apps}")")")/flux/cluster-config.yaml"
    if [[ -f "${cluster_config}" ]]; then
        registry "${cluster_config}"
        cache "${apps}" "${cluster_config}"
        target_reader "${apps}" "${cluster_config}"
        claude_access "${apps}" "${cluster_config}"
        claude_newrelic "${apps}"
        orchestrator_daily_review "${apps}" "${cluster_config}"
        nr_agent_logs "${apps}"
        nr_agent_log_lines "${apps}"
        newrelic_tf_vars "${apps}"
        app_namespaces "${apps}"
        infra_depends "${apps}" "${cluster_config}"
        pushed_secrets "${apps}"
        session_store "${apps}" "${cluster_config}"
        listener "${apps}" "${cluster_config}"
        stdout_log "${apps}"
        buildkit_limits "${apps}" "${cluster_config}"
        loki_requests "${apps}" "${cluster_config}"
        loki_limits "${apps}"
        loki_pattern_timeouts "${apps}" "${cluster_config}"
        loki_kind_pattern_ingester "${apps}" "${cluster_config}"
        mimir_kind "${apps}" "${cluster_config}"
        grafana_kind_persistence "${apps}" "${cluster_config}"
    elif [[ "${render}" == "true" ]]; then
        fail "${apps}: no ${cluster_config} for its variables"
        continue
    fi
    [[ "${render}" == "true" ]] || continue

    app_count="$(yq '.spec.defaultValues.apps // [] | length' "${apps}")"
    for ((a = 0; a < app_count; a++)); do
        if [[ "$(yq ".spec.defaultValues.apps[${a}].infra != null" "${apps}")" == "true" ]]; then
            infra "${apps}" "${a}" "${cluster_config}"
        fi
        release_count="$(yq ".spec.defaultValues.apps[${a}].releases // [] | length" "${apps}")"
        for ((r = 0; r < release_count; r++)); do
            if [[ "$(yq -r ".spec.defaultValues.apps[${a}].releases[${r}].chart" "${apps}")" == "${ARC_RUNNERS_CHART}" ]]; then
                release "${apps}" "${a}" "${r}" "${cluster_config}"
            else
                source_release "${apps}" "${a}" "${r}" "${cluster_config}"
            fi
        done
    done
done

if [[ "${failures}" -gt 0 ]]; then
    echo "${failures} check(s) failed" >&2
    exit 1
fi
echo "apps checks passed"
