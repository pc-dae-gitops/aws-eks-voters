> **Classification:** Internal
> **Document Status:** Draft v0.17
> **Review Status:** Unreviewed AI output

# Template for deploying K8s Cluster

This repository contains the template for deploying a K8s cluster on a MacBook. Use this repository template to create a new repository and follow the instructions below to deploy a K8s cluster. It can also be used to deploy to a OpenShift CRC cluster running on a MacBook or an OpenShift hosted cluster.

It can use the Docker Kubernetes cluster deployed from the Docker Dashboard, or create a [kind](https://kind.sigs.k8s.io/) cluster. The scripts and shared configuration are in the [mac-k8s](https://github.com/UKE12446847/mac-k8s) repository, which should be cloned alongside your configuration repository.

## Prerequisites

- [Docker](https://docs.docker.com/get-docker/) (required for local cluster)
- [Kubectl](https://kubernetes.io/docs/tasks/tools/install-kubectl/) (required by various scripts)
- [Flux](https://fluxcd.io/docs/installation/) (required by various scripts)
- [vault cli](https://www.vaultproject.io/docs/install) (required by various scripts)
- [jq](https://stedolan.github.io/jq/download/) (required by various scripts)
- [yq](https://mikefarah.gitbook.io/yq/) v4 (required by various scripts)
- [envsubst](https://www.gnu.org/software/gettext/manual/html_node/envsubst-Invocation.html) (required by various scripts, `brew install gettext`)
- [openssl](https://www.openssl.org/source/) (required to generate cluster certificate)
- [kind](https://kind.sigs.k8s.io/docs/user/quick-start/#installation) (optional, required for the `--kind` option, `brew install kind`)
- [OpenShift Local (crc)](https://crc.dev/docs/installing/) and [oc](https://docs.openshift.com/container-platform/latest/cli_reference/openshift_cli/getting-started-cli.html) (optional, required for OpenShift Local clusters)
- [Helm](https://helm.sh/docs/intro/install/) (optional, required for kind clusters using the Cilium or Calico CNI)
- [direnv](https://direnv.net/docs/installation.html) (optional)
- envsubst-a8m - See below (required to parse template files)

```bash
curl -L https://github.com/a8m/envsubst/releases/download/v1.4.3/envsubst-`uname -s`-`uname -m` -o envsubst
chmod +x envsubst
sudo mv envsubst /usr/local/bin
```

## Setup

Once you have created your own configuration repository using this template, you will need to update the `.envrc` file with the correct values for your environment.
Replace `...` occurrences with the correct values.

### Secrets

The `.envrc` file is committed to your repository, so it must never contain tokens or passwords. Set these in your bash profile, e.g. `~/.bash_profile`, instead.

The `setup.sh` script assumes you have two GitHub fine-grained PAT tokens.

```bash
export GITHUB_TOKEN_GITOPS_WRITE=...
export GITHUB_TOKEN_GITOPS_READ=...
```

The `GITHUB_TOKEN_GITOPS_WRITE` token should have write access to your configuration repository, i.e. the repository you create from this template.
The `GITHUB_TOKEN_GITOPS_READ` needs read access for the `mac-k8s` repository and your configuration repository.

Flux posts each Kustomization's result as a commit status, with `GITHUB_TOKEN_GITOPS_WRITE` by default. A fine-grained token only covers one owner's repositories, so statuses on an app's source repository with another owner, e.g. `pc-dae-voters/voters`, get a 403 and notification-controller logs an error for each, which fires the `KubePodLogErrors` alert. To avoid that, create a GitHub App with only the Repository permission **Commit statuses: read and write** and no webhook, install it on each owner the cluster applies from, e.g. `pc-dae-gitops` and `pc-dae-voters`, and set its ID and private key too. mac-k8s's `bin/secrets.sh` then gives Flux's commit status Providers the App instead of the token, see the Flux commit statuses section of the mac-k8s README. Set them, or change them, before running `setup.sh`, or run `bin/secrets.sh` again afterwards.

```bash
export GITHUB_STATUS_APP_ID=...
export GITHUB_STATUS_APP_PRIVATE_KEY="$(cat .../<app name>.<date>.private-key.pem)"
```

Kind clusters use a local pull-through cache for Docker Hub. Docker Hub credentials are optional but give a higher pull rate limit. The `.envrc` sets `DOCKERHUB_USER` from `DOCKERREGISTRY` and `DOCKERHUB_TOKEN` from a `DOCKERHUB_CREDS` variable, so set a Docker Hub [personal access token](https://docs.docker.com/security/for-developers/access-tokens/) with read-only access in your bash profile.

```bash
export DOCKERHUB_CREDS=...
```

The observability apps in `local-cluster/apps/inputs/apps.yaml` take their secrets from environment variables too, e.g. `GRAFANA_ADMIN_PASSWORD` for the Grafana admin login.

```bash
export GRAFANA_ADMIN_PASSWORD=...
```

The observability is moving to New Relic, issue #405. Both clusters' `nr-agent` apps, the New Relic Kubernetes agent, and the voters apps' New Relic APM Java agent, `votersNewRelic`, send to the New Relic account whose ingest license key is `NEWRELIC_LICENSE_KEY`. `deploy-apps.sh` writes it to Vault, as the `newrelic-key` secret of the `nr-agent` and `voters` apps. The `nr-agent` apps send every namespace's container logs except `kube-public`, `kube-node-lease`, New Relic's own and the observability stack's, so New Relic's `KubePodLogErrors` and `KubePodLogWarnings` cover the platform's components and the runners, e.g. `flux-system`, `external-secrets` and `claude-*`, as Grafana's rules on Loki do. The chart's default leaves those out to send less, so more logs count against the account's ingest; see pc-dae/observability's `newrelic/README.md`, Sending less data. To make up for that, they send only warn, error and unlevelled lines: their `logs.excludeLines` drop the info, debug and trace lines in each format the cluster's logs have, e.g. `level=info`, `"level":"info"`, `[INFO]`, `INFO`, zerolog's `INF`, klog's `I<mmdd>` and PostgreSQL's `LOG:`, about 93% of the lines when it was added, as `lowDataMode` only lowers the agents' sample rates and log attributes and doesn't filter levels.

```bash
export NEWRELIC_LICENSE_KEY=...
```

The Claude agents read New Relic with `nr-query`, which runs NRQL through New Relic's NerdGraph API, see the Metrics, logs and alerts section of the mac-k8s README, pc-dae-gitops/mac-k8s#226. Each `claude-*` app's `claude-newrelic-api-key` secret has the API key, `CLAUDE_NEWRELIC_API_KEY`, and the account's ID, `NEWRELIC_ACCOUNT_ID`, and its runner set passes them to the agent, with `CLAUDE_AGENT_NEWRELIC_REGION: EU`. The key is a **User** key, `NRAK-...`, of a dedicated New Relic user with only the **Read only** standard role, e.g. `claude-agent`, never an admin's: a User key can't be made read only by the client, so the user's role is what keeps the agent from changing New Relic. `deploy-apps.sh` writes it to Vault, so set both before running it. New Relic's own MCP server, `CLAUDE_AGENT_NEWRELIC_MCP`, stays off until the organisation allows it.

```bash
export CLAUDE_NEWRELIC_API_KEY=NRAK-...
export NEWRELIC_ACCOUNT_ID=...
```

New Relic's alerts reach this repository's alerts workflow as `repository_dispatch` events, as Grafana's do, see pc-dae/observability's `newrelic/terraform/README.md`. New Relic keeps the token in its webhook destination and can't refresh a GitHub App's installation token, so it needs a fine-grained personal access token, not a classic one, with only this repository selected and the Repository permission **Contents: read and write**, which `POST /repos/{owner}/{repo}/dispatches` needs, plus the **Metadata: read** that GitHub adds. Set its expiry as your policy allows and rotate it before it expires. Set it as `NEWRELIC_GITHUB_TOKEN`; `deploy-apps.sh` writes it to Vault as the kind cluster's `newrelic` app's `tf-vars` `github_token`, and `bin/ci-apps.sh` checks `tf-vars` has it. The Grafana, Mimir, Loki and otel apps stay until New Relic's alerts are shown to cover Grafana's, issue #405, so until then both raise issues, and one fault can raise one of each.

```bash
export NEWRELIC_GITHUB_TOKEN=github_pat_...
```

The kind cluster's `newrelic` app, in the `newrelic-alerts` namespace, applies pc-dae/observability's `newrelic/flux`, the `Terraform` object that creates New Relic's dashboards and alert conditions from its `newrelic/terraform`, with tofu-controller. It has no `sourceSecret`, as pc-dae/observability is public: mac-k8s's apps ResourceSet copies an `infra` app's `sourceSecret` to `flux-system` before the ExternalSecret that makes it exists, which fails the whole ResourceSet, pc-dae-gitops/mac-k8s#233, so `bin/ci-apps.sh` fails an app with both. It runs on the kind cluster, not the EKS cluster, so the alerts outlive the EKS cluster, and covers both clusters, as both send to one account. Its `tf-vars` secret has the account's ID, `NEWRELIC_ACCOUNT_ID`, and a User key, `NEWRELIC_API_KEY`, of a user who can manage dashboards, alert policies and workflows, not the Claude agents' read-only one. `deploy-apps.sh` writes it to Vault, and the app's `infra.dependsOn` is `tofu-controller`, which mac-k8s's `setup.sh` writes to `local-cluster/flux/tofu-controller.yaml` when an app has `infra`, pc-dae-gitops/mac-k8s#229, so run `setup.sh` again once this is merged. Check it with `flux get ks tofu-controller newrelic-infra`, `kubectl get terraform -n flux-system` and, after its first apply, New Relic's Kubernetes and Voters APM dashboards.

```bash
export NEWRELIC_API_KEY=NRAK-...
```

The Claude agent's apps take theirs from environment variables too: `CLAUDE_CODE_OAUTH_TOKEN` and, for both clusters' Claude orchestration servers, its GitHub App's ID and private key, see [EKS](#eks). `deploy-apps.sh` fails while one isn't set.

```bash
export GITHUB_CLAUDE_ORCHESTRATOR_APP_ID=...
export GITHUB_CLAUDE_ORCHESTRATOR_APP_PRIVATE_KEY="$(cat .../<app name>.<date>.private-key.pem)"
```

Other secrets are loaded into Vault by `secrets.sh` from JSON files in `resources/secrets`, the file path is the Vault secret name. These files are passed through `envsubst`, so reference environment variables set in your bash profile rather than putting secret values in them.

When a pull request adds an app in a new namespace to an `apps.yaml`, or moves an app to one, run `deploy-apps.sh` for that cluster, from this repository's top level folder, after it merges. `deploy-apps.sh` writes the namespace's Vault role, which its `vault` SecretStore logs in with. Until it runs, Vault answers `invalid role name "<namespace>"`, so the namespace's ExternalSecrets don't sync. The namespace's Kustomization, `namespace-<namespace>`, then fails its health checks, and the app's Kustomizations wait on it, so the app is never deployed. For example, the `mimir` app, issue #253:

```bash
kubectl -n mimir describe secretstore vault    # invalid role name "mimir" until deploy-apps.sh runs
deploy-apps.sh
kubectl -n mimir get secretstore,externalsecret  # Ready, SecretSynced
```

An app can name scripts for `deploy-apps.sh` to run before and after it configures that app, pc-dae-gitops/mac-k8s#207, for a deployment step that Flux and the cluster's configuration can't do:

```yaml
- name: grafana
  namespace: grafana
  deploy:
    preScript: bin/apps/grafana-pre.sh   # before the app's corp config, Vault secrets, policy and role
    postScript: bin/apps/grafana-post.sh # after them
```

`deploy-apps.sh` runs them with `bash`, from this repository's top level folder, with your Vault session and kubeconfig, and `appName`, `nameSpace`, `CLUSTER_TYPE`, `CLUSTER_NAME` and the `VAULT_*` settings exported. A script that fails stops the run, and `deploy-apps.sh --skip-hooks` skips them. As they run with Vault's root token, review them as you would `deploy-apps.sh` itself. `bin/ci-apps.sh` checks that:

- `deploy` only has `preScript` and `postScript`, each a path
- each script is in `bin/apps/`, so a change to it runs the apps checks
- each script is tracked by git with mode `100755`, so `git update-index --chmod=+x` it
- each script passes `shellcheck`

Both clusters' `grafana` apps have a `postScript`, `bin/apps/grafana-post.sh`, #397. External Secrets only overwrites a Vault secret it wrote itself, one whose custom metadata has `managed-by: external-secrets`. A `deploy-apps.sh` older than pc-dae-gitops/mac-k8s#179 wrote the `claude-grafana-viewer-token` secret's `{ pushed: true }` marker to Vault as a `pushed` key. The grafana chart's PushSecret then never wrote the token, and the Claude agent's Grafana MCP server got 401s. For each of the app's PushSecrets that writes an `apps/grafana/<name>` path, the script deletes that Vault secret, but only when it exists and External Secrets didn't write it, and then annotates the PushSecret so it syncs again at once. It leaves a secret External Secrets wrote, or one that doesn't exist yet, alone, so running it again changes nothing. It fails on any other Vault error, e.g. a denied read. `bin/ci-grafana-post-test.sh` tests it with `vault` and `kubectl` stubs.

### DNS

Ingress host names are subdomains of `local_dns`, set in `.envrc`, which defaults to `kubernetes.local.internal`. Add the host names you use to `/etc/hosts`, e.g.

```text
127.0.0.1        vault.kubernetes.local.internal grafana.kubernetes.local.internal loki.kubernetes.local.internal mimir.kubernetes.local.internal voters.kubernetes.local.internal
```

`setup.sh` warns if `vault.${local_dns}` does not resolve.

### Certificate Authority

`setup.sh` first creates a CA certificate in `resources/CA.cer`, with its key in `resources/CA.key`, using `ca-cert.sh`. It adds the CA certificate to the macOS System keychain as a trusted root, prompting for an admin user name and password.

The CA is used by cert-manager to issue ingress certificates and, for kind clusters, as the Kubernetes cluster CA, so the API server and kubelet certificates are trusted too. The CA certificate is committed to your repository but the key is not, keep a secure backup of `resources/CA.key` if you want to reuse the CA on another machine.

## Deploy

Change into your configuration repository and do `direnv allow` to source the `.envrc` file.

The `.envrc` puts your mac-k8s clone's `bin`, `${utils_dir}/bin`, at the top of your `PATH`, moving it there if it's already further down. So `setup.sh`, `deploy-apps.sh` and the other scripts you run are that clone's, the one you `git pull`, not an older copy elsewhere on your `PATH`. An older `setup.sh` found first ran an older `deploy-apps.sh`, which wrote stale Vault secrets and policies, #397. It uses mac-k8s's `add_to_path --top` when its `bin/lib.sh` has it, and does the same itself with an older mac-k8s. Run `type -a setup.sh` to check which copy you get.

### Docker Kubernetes

Start or reset the Kubernetes cluster using the Docker Dashboard, then run the `setup.sh` script.

### Kind

Run `setup.sh --kind` to create a kind cluster and deploy to it. If a kind cluster named `$KIND_CLUSTER_NAME`, default `local`, already exists it is used rather than recreated. The cluster can also be created on its own using `kind-cluster.sh`.

Kind clusters are configured using the following environment variables, set in `.envrc`. See `kind-cluster.sh --help` for details.

| Variable | Description | Default |
| --- | --- | --- |
| `KIND_K8S_VERSION` | Kubernetes version, must be a [node image](https://github.com/kubernetes-sigs/kind/releases) supported by the installed kind release | kind release default |
| `KIND_CNI` | `kindnet`, `cilium` or `calico` | `kindnet` |
| `KIND_EXTRAS` | Optional features, see below, this repository's `.envrc` adds `host-data` | `ca metrics registry mirror` |
| `KIND_HTTP_PORT`, `KIND_HTTPS_PORT` | Host ports for the ingress controller | `80` and `443` |
| `KIND_DATA_DIR` | Host directory for persistent volumes and audit logs | `~/.kind/<cluster name>` |
| `KIND_HOST_DATA_DIR` | Host directory the `host-data` extra mounts read only at `/var/local-host-data` on every node, this repository's `.envrc` sets it to the voters data folder, `../../pc-dae-voters/data` relative to this repository, e.g. `~/go/src/github.com/pc-dae-voters/data` | none, required by `host-data` |

The available extras are:

| Extra | Description |
| --- | --- |
| `ca` | Uses `resources/CA.cer` as the Kubernetes cluster CA |
| `metrics` | Exposes control plane metrics (etcd, controller manager, scheduler, kube-proxy) and uses kubelet serving certificates signed by the cluster CA, e.g. for OpenTelemetry collector kubeletstats and prometheus receivers |
| `registry` | Local image registry, push images to `localhost:5001` |
| `mirror` | Pull-through caches for docker.io, registry.k8s.io, ghcr.io and quay.io, so images are cached when clusters are recreated |
| `audit` | Kubernetes API audit logging to `$KIND_DATA_DIR/audit` |
| `host-data` | Mounts `$KIND_HOST_DATA_DIR` read only at `/var/local-host-data` on every node, used by the voters app's `voters-loader` Job. Only applied when the cluster is created, recreate it with `kind-cluster.sh --delete` then `setup.sh --kind` to add it |

The kind configuration is the `resources/kind.yaml` file in the mac-k8s repository, unless your configuration repository has its own `resources/kind.yaml`. To change it, copy it to `resources/kind.yaml` in your configuration repository and edit it, it is passed through `envsubst` so it can reference environment variables. Extras can be overridden or added in the same way, in `resources/kind-extras`.

This repository has its own `resources/kind.yaml`: one node, rather than mac-k8s's control plane and two workers, which reserves memory for the system, see [Memory](#memory). It only applies when the cluster is created, recreate the cluster to use it.

### Memory

The kind cluster runs on a 24GB MacBook Air with the observability apps, the voters app, and the CI, Claude agent and CD runners of four repositories. It struggled before: Docker Desktop's VM ran out of memory and the Mac slowed down. These were the causes:

- **Three nodes.** kind's nodes are containers in Docker Desktop's VM, and each reports the whole VM's memory. With mac-k8s's control plane and two workers, the scheduler thought it had three times the memory there was, so it started pods until the VM ran out.
- **The runner scale sets' listeners.** The arc-runners chart's listener requests 500m CPU and 1Gi of memory, but it idles at about 1m CPU and 10Mi. The eleven scale sets' listeners requested 5.5 CPUs and 11Gi.
- **The observability charts' defaults.** These are sized for bigger clusters: two otel gateways, and otel, VictoriaMetrics and Grafana limits of 1Gi to 2Gi each, 11Gi of limits in total. [#13](https://github.com/pc-dae-gitops/aws-eks-voters/pull/13) added the apps to the kind cluster, and they were commented out again the same day.
- **Runner concurrency and sizes.** Up to 6 CI runners per repository, 3 Claude agent runners and 3 CD runners, each with the chart's 8Gi limit, and a BuildKit sidecar with another 8Gi for each CD runner.

The distributed Mimir, with MinIO and Kafka, the distributed VictoriaMetrics, VMCluster, and the distributed Loki only ran on the EKS cluster, the kind cluster's otel collectors sent to them. They need several GiB each and aren't for a laptop.

The kind cluster now has:

- **One node**, `resources/kind.yaml`. It reserves 2Gi of memory for the system, `systemReserved`, and the kubelet evicts pods when the VM has less than 500Mi free. A pod that doesn't fit stays Pending, e.g. a runner waits for another to finish, rather than the VM running out of memory.
- **Listeners that request 25m CPU and 64Mi.** This is the same as the EKS cluster's listeners.
- **The observability charts' single instance modes, with smaller resources.** One otel gateway, a monolithic Mimir and a monolithic Loki, with the requests and limits in this table:

  | Pod | Request | Limit |
  | --- | --- | --- |
  | otel-node, one per node | 128Mi | 512Mi |
  | otel-cluster | 256Mi | 768Mi |
  | otel-gateway | 200Mi | 2Gi |
  | Mimir, monolithic, see [#251](https://github.com/pc-dae-gitops/aws-eks-voters/issues/251), [#281](https://github.com/pc-dae-gitops/aws-eks-voters/issues/281), [#354](https://github.com/pc-dae-gitops/aws-eks-voters/issues/354) and [#368](https://github.com/pc-dae-gitops/aws-eks-voters/issues/368) | 1Gi | 3Gi |
  | Loki, see [#202](https://github.com/pc-dae-gitops/aws-eks-voters/issues/202) and [#238](https://github.com/pc-dae-gitops/aws-eks-voters/issues/238) | 1536Mi | 2560Mi |
  | Grafana | 256Mi | 1Gi |

  The gateway's `memory_limiter` refuses data above its soft limit. The chart's default is 60% of the memory limit, and the gateway stayed above it and refused most of its data, [#158](https://github.com/pc-dae-gitops/aws-eks-voters/issues/158). So the kind cluster's gateway sets `memoryLimiter.spikeLimitPercentage: 5`, which puts the soft limit at 70%, about 1434Mi, and `goMemLimitPercentage: 60`, about 1229MiB, so the Go GC works harder before data is refused. At 1536Mi the gateway's live heap was about 1.1Gi within two minutes of starting, with its sending queues empty, so it stayed above the 1075Mi soft limit and refused about a quarter of its metrics, [#235](https://github.com/pc-dae-gitops/aws-eks-voters/issues/235), and its limit is now 2Gi. GOMEMLIMIT is also below Grafana's KubeContainerMemoryHigh threshold, 70% of the limit: the Go GC lets the heap grow to GOMEMLIMIT, and with it at 70% of a 1536Mi limit the gateway sat at the threshold, fired the alert whenever it had a backlog, and was OOM killed replaying its queues, [#244](https://github.com/pc-dae-gitops/aws-eks-voters/issues/244). Its pprof extension is on, on localhost only, to find what holds that heap, see "Profiling the gateway" in the observability repository's `otel/README.md`. The node and cluster collectors send two requests at a time to the gateway, not eight, which limits what a replay of their queues has in flight in it. `bin/ci-apps.sh` checks that a gateway that sets these keeps `GOMEMLIMIT` at or below the soft limit, and at least 5 points below the alert's threshold. See "A gateway that refuses all data" in the observability repository's `otel/README.md`.

- **Fewer runners at a time, with requests about what a job uses.** Jobs beyond `maxRunners` wait in GitHub's queue. A runner the node has no room for waits as a Pending pod until another finishes.

  | Runner scale sets | `maxRunners` | Request | Limit |
  | --- | --- | --- | --- |
  | CI, `<owner>-<repository>-runners` | 3, was 6 | 1Gi | 4Gi |
  | Claude agent, `claude-*` | 2 | 1280Mi | 6Gi |
  | Claude agent's BuildKit sidecar | | 256Mi | 8Gi |
  | CD, `cd-*` | 1, was 3 | 512Mi | 2Gi |
  | CD's BuildKit sidecar | | 1Gi, was 2Gi | 6Gi |

  A CD runner pod requests no more memory than a Claude agent runner pod, 1536Mi each with their BuildKit sidecars, as the scheduler adds a native sidecar's request to the pod's. The CD pods' priority class puts them ahead of the other runners in the scheduler's queue, but with `preemptionPolicy: Never`, and the scheduler starts a smaller, lower priority pod that fits while a bigger one at the head of the queue doesn't. When the CD pods requested 2.5Gi, on a full node each finished agent run freed 1792Mi, the next Pending agent pod took it, and a release waited over an hour to publish, [#328](https://github.com/pc-dae-gitops/aws-eks-voters/issues/328). No bigger than an agent pod, a Pending CD pod fits in the memory any finished agent run frees, and goes first. A CI runner pod, 1Gi, fits in it too, and the CI runner scale sets' priority class, 500, below CD's 1000, puts their pods ahead of the agents', which keep the default, 0, so on a full node CI isn't starved by agent runs, most of which alerts start. BuildKit can still use up to its 6Gi limit when the node has the memory free.

`bin/ci-local-memory.sh` checks that the pods that always run, and one runner of each kind, fit in the node's allocatable memory, and that no CD runner pod requests more than the smallest Claude agent runner pod. It assumes a Docker VM with 16GB, and prints each pod's requests and limits. With this configuration the node has 13.5Gi allocatable. The pods that always run request 7.2Gi, including a 2Gi estimate for mac-k8s's core apps, and with one runner of each kind 11.2Gi.

Mimir, the observability mimir chart's `mode: monolithic`, one process with its blocks on a 10Gi volume and 14 days' retention, requests 1Gi and is limited to 3Gi, with `GOMEMLIMIT` at 40% of the limit, `monolithic.goMemLimitPercentage`, about 1228MiB, not the chart's 85%. It replaced a VictoriaMetrics VMSingle, [#251](https://github.com/pc-dae-gitops/aws-eks-voters/issues/251), which requested 768Mi and was limited to 1.5Gi, as it used up to 950Mi after the Mac woke from sleep, while it ingested the metrics the collectors queued, [#176](https://github.com/pc-dae-gitops/aws-eks-voters/issues/176). Mimir started with that 1.5Gi limit and a 512Mi request. Its ingester holds the last two hours' series in memory, about 260k series here, and its heap in use peaked at about 1050Mi. With `GOMEMLIMIT` at 85%, 1305MiB, the Go GC let the heap grow towards it, so its working set sat at 1.0Gi to 1.3Gi, above Grafana's KubeContainerMemoryHigh threshold, 70% of the limit, and the alert fired, [#281](https://github.com/pc-dae-gitops/aws-eks-voters/issues/281). At 2Gi, `GOMEMLIMIT` was above that heap and 10 points below the alert's threshold, about 1434Mi, as for the otel gateway. But Mimir's working set also holds the page cache of the blocks, WAL and chunks it reads and writes, up to about 450Mi, so with its RSS at about 1.0Gi to 1.15Gi its working set reached 1600Mi and the alert fired again, [#368](https://github.com/pc-dae-gitops/aws-eks-voters/issues/368). Its limit is now 3Gi, with `GOMEMLIMIT` at 40%, still about 1228MiB, 922MiB below the alert's threshold, about 2150Mi. The request stays 1Gi, so the node's requests don't change. `bin/ci-apps.sh` checks that a monolithic Mimir's `GOMEMLIMIT` is at least 5 points, and at least 512MiB, below the threshold. Most of its series are the API server's histograms, about 80k of its 140k active series, which the kubernetes-mixin's API server dashboard and alerts use. The otel-cluster chart's `drop_metrics.victoriametrics` could drop them from Mimir, at the cost of that dashboard, if its memory keeps growing. Check its use with `kubectl -n mimir top pod mimir-0` after a few days, and after the Mac wakes, and raise the limit with the series it holds.

Tempo, the traces store, requests 256Mi and is limited to 1Gi, the observability tempo chart's defaults, which suit the voters apps' few spans a second, with `GOMEMLIMIT` at 60% of the limit, `goMemLimitPercentage`, about 614MiB, not the chart's 85%, so its working set stays below KubeContainerMemoryHigh's threshold, as for Mimir. Its metrics generator, for Grafana's service map, is off, as it uses more memory. Its 256Mi took the pods that always run from 7.0Gi to 7.2Gi, and with one runner of each kind from 11.0Gi to 11.2Gi, [#321](https://github.com/pc-dae-gitops/aws-eks-voters/issues/321). The otel gateway's traces pipeline adds a little to its load; its traces sending queue is in memory, not persistent, so it doesn't add to the replay after a restart. `bin/ci-apps.sh` checks that Tempo's `GOMEMLIMIT` is at least 5 points below the threshold, and that the chart renders it. Check its use with `kubectl -n tempo top pod tempo-0`.

Grafana requests 256Mi and is limited to 1280Mi, not 1Gi. It uses about 450Mi to 520Mi, and peaks above 700Mi, most likely while it evaluates the alert rules and loads dashboards, which fired the KubeContainerMemoryHigh alert, above 70% of the limit, [#186](https://github.com/pc-dae-gitops/aws-eks-voters/issues/186) and [#234](https://github.com/pc-dae-gitops/aws-eks-voters/issues/234). Raising the limit doesn't change its request, so the pods still fit as before.

Loki requests 1536Mi and is limited to 2560Mi, so the upstream chart sets `GOMEMLIMIT` to 2176MiB, 85% of the limit. At a 2Gi limit it used about 1650Mi after a few hours, close to its 1740MiB `GOMEMLIMIT`, so the Go GC took its CPU, and its gRPC calls to its own pattern ingester and ingester timed out, more each hour, which fired `KubePodLogErrors` for `loki-0`, [#238](https://github.com/pc-dae-gitops/aws-eks-voters/issues/238).

Loki's pattern ingester, which mines the patterns Grafana's Logs Drilldown shows, is off on the kind cluster, `loki.loki.pattern_ingester.enabled: false`, so Logs Drilldown has no Patterns tab there; the EKS cluster's Loki keeps it. Its patterns held more of Loki's heap than any other part of Loki, 1.6GB of 2GB at Loki's defaults, [#260](https://github.com/pc-dae-gitops/aws-eks-voters/issues/260). Keeping them for 1h, then in 15m chunks, [#273](https://github.com/pc-dae-gitops/aws-eks-voters/issues/273), still left them with 57% of the heap, and Loki went back over 70% of its limit, which fired `KubeContainerMemoryHigh`, [#291](https://github.com/pc-dae-gitops/aws-eks-voters/issues/291). `bin/ci-apps.sh` checks that the kind cluster's monolithic Loki disables it.

Set Docker Desktop's resources, in Settings > Resources > Advanced, before you create the cluster:

- **Memory limit: 16GB.** This leaves 8GB for macOS and its apps.
- **Swap: 1GB**, Docker Desktop's default.
- **CPU limit: two fewer than the Mac's cores.** A CD job's two-platform build emulates the other platform with QEMU and keeps BuildKit's 4 CPUs busy.

With a different memory limit, check the apps still fit with `LOCAL_DOCKER_MEMORY=<limit>Gi bin/ci-local-memory.sh`.

To move an existing cluster to one node, recreate it with `kind-cluster.sh --delete`, then `setup.sh --kind`, which initialises Vault and runs `deploy-apps.sh` to write the apps' secrets again. The persistent volumes, e.g. the voters database, Loki's and Mimir's, start empty. Check the node's allocatable memory and what is requested of it with `kubectl describe node`, under Allocatable and Allocated resources. Check what the pods use with `kubectl top pods -A --sort-by=memory`. Then compare `LOCAL_CORE_MEMORY`, the estimate for mac-k8s's apps in `bin/ci-local-memory.sh`, with the requests of the flux-system, vault, cert-manager, ingress-nginx, external-secrets, kyverno and kube-system pods, the apps in `apps.yaml`, e.g. consul and claude-orchestrator, are rendered.

### OpenShift Local (crc)

For a local CRC cluster [instructions](https://crc.dev/docs/using/) to deploy a local OpenShift cluster.

> Before running `setup.sh`, set following configuration setting and start the crc cluster...
>
> ```bash
> crc config set cpus 8
> crc config set memory 20000
> crc config set disk-size 200
> crc config set enable-cluster-monitoring true
> crc start
> ```

Then use the `oc login` command to login to the cluster. You can automate this process by adding the password to your `~/.bash_profile` file. After doing so you need to source the `~/.bash_profile` or set perform the export command in your shell.

```bash
export CRC_PASSWORD=...
oc login -u kubeadmin -p ${CRC_PASSWORD}  https://api.crc.testing:6443
```

Then run the `setup.sh` script. `setup.sh` detects an OpenShift Local cluster when the current context's api server is `https://api.crc.testing:6443` and runs `crc-setup.sh`, which deploys the OpenShift equivalents of the core components using `resources/flux-crc.yaml` in the mac-k8s repository, see the mac-k8s README.

For OpenShift Local clusters, `crc-setup.sh` configures OVN-Kubernetes to route egress traffic via the host network stack, setting `routingViaHost` in the cluster network operator configuration, if not already set, and waits for the network operator to apply the change.

Docker Kubernetes and OpenShift Local both bind ports 80 and 443 on the host, so only run one of them at a time.

### Deployed components

The `setup.sh` script deploys Flux, which deploys core utilities: Kyverno, cert-manager, ingress-nginx, Vault, External Secrets, Reloader, Secrets Store CSI driver, metrics-server and kube-state-metrics. It then initialises and unseals Vault and loads secrets. ingress-nginx serves a wildcard certificate for `*.<dnsSuffix>`, signed by the local CA, and a "Service not found" page for hosts without an ingress.

### EKS

This repository is configured to create the `voters` EKS cluster in `eu-west-1`, using a kind cluster running [tofu-controller](https://github.com/flux-iac/tofu-controller). The kind cluster is configured by `local-cluster`, the EKS cluster by `target-cluster`. Get AWS credentials for the session, e.g. `aws sso login`, then run:

```bash
setup.sh --kind --target eks
```

This creates the kind and EKS clusters, writes `target-cluster/.envrc`, which points `KUBECONFIG` at `~/.kube/eks-voters.yaml`, then runs `setup.sh` in `target-cluster` to deploy the core addons and the apps in `target-cluster/apps/inputs/apps.yaml` to the EKS cluster. Use a shell in `target-cluster` for the EKS cluster, e.g. to run `setup.sh` again after changing its apps.

The AWS credentials used by tofu-controller are in `creds/aws.sh`, which is not in git, and Vault. When they expire, get new credentials for the session and run `aws-creds.sh`. See the EKS section of the mac-k8s README for the settings and how the cluster is created, and `eks-teardown.sh` to destroy it.

The EKS cluster runs Claude agent and CD runner scale sets too, the `claude-*` and `cd-*` apps in `target-cluster/apps/inputs/apps.yaml`, named `aws-claude-<owner>-<repository>` and `aws-cd-<owner>-<repository>` so they don't clash with the kind cluster's `claude-<owner>-<repository>` and `cd-<owner>-<repository>`, as GitHub registers a scale set by name. A repository's `CLAUDE_AGENT_RUNNER` Actions variable chooses which its agent runs on, e.g. `gh variable set CLAUDE_AGENT_RUNNER --repo pc-dae-voters/voters --body aws-claude-pc-dae-voters-voters`, delete it to go back to the kind cluster's, see the Claude agent section of the mac-k8s README. A repository's CD workflow names its `cd-*` scale set in `runs-on`, so it needs a variable like it to publish from the EKS cluster's.

Every Claude agent can read its own cluster's Grafana, and the EKS cluster's agents the EKS cluster and its AWS account, read only:

- On the kind cluster, the `claude-*` apps don't set the arc-runners chart's `targetReader`, #400. It mounts the read-only role's credentials and the EKS kubeconfig that mac-k8s's `aws-creds.sh` and `eks-target.sh --finish` write to Vault, so the agent can read EKS with `kubectl --kubeconfig "$TARGET_KUBECONFIG"` and AWS with the `aws` CLI. But while there is no EKS cluster those Vault secrets don't exist, so each app's `claude-target` ExternalSecret stayed `SecretSyncedError`, and when there is, the repositories' `CLAUDE_AGENT_RUNNER` variables send their agents to the EKS cluster's `aws-claude-*` scale sets, which read it in-cluster. To look at the EKS cluster from the kind cluster's agents, e.g. while it is being created, set `targetReader.enabled` and `vaultSecretsPrefix: ${vaultSecretsPrefix:=}` in the app's release values and run mac-k8s's `deploy-apps.sh`, it gives the app's Vault role read access to the two secrets, see the Claude agent section of the mac-k8s README.
- On the EKS cluster, `local-cluster/flux/eks-config.yaml`'s `claude_agent_namespaces` lists the `claude-*` apps' namespaces, so mac-k8s's `terraform/aws/eks/claude-agent.tf` gives each one's `claude-runner-sa` the read-only role through EKS Pod Identity. Their releases set `AWS_REGION`, as Pod Identity doesn't. Add a new `claude-*` app's namespace to it, `bin/ci-apps.sh` checks they match.
- Each `claude-*` app has the `claude-grafana-viewer-token` secret, the Grafana Viewer token, and `CLAUDE_AGENT_GRAFANA_URL`, for the agent's read-only Grafana MCP server, see the Metrics, logs and alerts section of the mac-k8s README. The EKS cluster's runners use Grafana's Service, `http://grafana.grafana.svc`. The kind cluster's use their own cluster's Grafana, not the EKS cluster's, as their alerts come from it and the EKS cluster may not exist, which `bin/ci-apps.sh` checks: its ingress, `https://grafana.${dnsSuffix}`, trusting the local CA, `resources/CA.cer`, which issues its certificate, with the chart's `customCA` and `CLAUDE_AGENT_GRAFANA_CA_FILE`. In the kind cluster's pods the ingress domain resolves to the Mac's loopback, so the runner sets' `runner.hostAliases` send `grafana.${dnsSuffix}` to the ingress Service's IP, the cluster-config's `clusterIP`, as the vault chart does. A token only works in the Grafana that made it, so each cluster's `grafana` app makes its own, nobody makes it by hand, #330: the observability grafana chart's `serviceAccountTokens`, a Helm hook Job and a CronJob every 30 minutes, creates the `claude-agent` service account with the Viewer role, replaces a missing, expired or revoked token, and keeps it in the `claude-grafana-viewer-token` Secret in the `grafana` namespace, and its PushSecret writes it to Vault at `apps/grafana/claude-grafana-viewer-token`. The `grafana` app's `claude-grafana-viewer-token` secret is `pushed: true`, so mac-k8s's `deploy-apps.sh` doesn't write it but gives the `grafana` namespace's Vault role create, update and read on that one path, and the `claude-*` apps read it with `apps/grafana/claude-grafana-viewer-token: {external: true}`, a Secret named after the path's basename. When the `grafana` app's Vault policy is new, e.g. on a new cluster, or the first time after #330, run `deploy-apps.sh` for the cluster once, so the PushSecret may write; until then it reports `permission denied` and the runner sets' ExternalSecret doesn't sync. To make the token at once rather than at the CronJob's next run, `kubectl -n grafana create job --from=cronjob/grafana-sa-tokens grafana-sa-tokens-now`.

Both clusters run the Claude orchestration server and session store, the `claude-orchestrator` app in `local-cluster/apps/inputs/apps.yaml` and `target-cluster/apps/inputs/apps.yaml`, from mac-k8s's `local-cluster/apps/claude-orchestrator/chart`, see `images/claude-orchestrator/README.md` in mac-k8s. A repository's issues, pull requests and workflow jobs can only be managed from one place, as two servers would both nudge and merge. So each server manages only the repositories whose `RUNNER_PREFIX` Actions variable, the repository's or else its organisation's, names its cluster, the same variable that moves their runners, see Where the runners run in the mac-k8s README. The kind cluster's has `config.runnerPrefix: local`, for the repositories whose `RUNNER_PREFIX` is unset or `local`, and the EKS cluster's `runnerPrefix: aws`. `setup.sh --target eks` sets `RUNNER_PREFIX` to `aws` on the organisations once the EKS cluster's Claude agent runners are ready, and `eks-teardown.sh` removes it, so they switch every repository between the two, and a repository's own `RUNNER_PREFIX` can keep it on either. The kind cluster's server can stay running, it does nothing for a repository whose `RUNNER_PREFIX` is `aws`. This needs a server that reads `runnerPrefix`, pc-dae-gitops/mac-k8s#120, `bin/ci-apps.sh` fails while mac-k8s's chart doesn't declare it. Each cluster's `claude-*` apps' releases set the arc-runners chart's `sessionStore`, at their own cluster's server, `http://claude-orchestrator.claude-orchestrator.svc:8080`, so an agent run carries on its last run's conversation on the issue or pull request. The two clusters' session stores are separate, so the first run after a switch starts a new conversation. Until the server answers, the agent starts a new conversation, as it did before. Its NetworkPolicy lets only the namespaces in its `config.repositories`, the `claude-*` apps', reach the session store, so add a new `claude-*` app's namespace and repository there too, `bin/ci-apps.sh` checks they match.

- Create a GitHub App, e.g. `pc-dae-claude-orchestrator`, with no webhook, and the Repository permissions Actions, Contents, Issues and Pull requests read and write, and Checks, Metadata and Variables read, Variables to read `RUNNER_PREFIX`. Both clusters' servers use the same App. Install it on the repositories in `config.repositories`. No installation IDs are needed, the server looks each repository's installation up with the App's JWT.
- Set `GITHUB_CLAUDE_ORCHESTRATOR_APP_ID` and `GITHUB_CLAUDE_ORCHESTRATOR_APP_PRIVATE_KEY` in your bash profile, see [Secrets](#secrets), and run `deploy-apps.sh`, which writes them to each cluster's Vault, as the app's `claude-orchestrator-github-app` secret, and fails while they aren't set.
- It started with `dryRun: true`, logging what it would do, and now runs with `dryRun: false`, the kind cluster's from issue #159 and the EKS cluster's from issue #167. Read its log with `kubectl logs -n claude-orchestrator claude-orchestrator-0`. Set a repository's `merge: true` only once its `claude.yaml` passes `merge-on-approval: false`, so the server and the agent's merge job never both merge, and set it the same in both clusters' apps, `bin/ci-orchestrator-merge.sh` checks both. This repository has switched: its `claude.yaml` passes `merge-on-approval: false` and both servers have `merge: true` for it. To roll a repository back, set `merge: false` first, then remove `merge-on-approval: false`.
- Both servers have the recovery actions API turned on, issue #230 and pc-dae-gitops/mac-k8s#136, with `config.actions.enabled: true`, and `config.actions.dryRun: false` since issue #266. The agent's `cluster-action` asks its own cluster's server to restart a Deployment, StatefulSet or DaemonSet, delete an object that Flux or a controller recreates, reconcile a Flux object, force a HelmRelease, or suspend and resume a Kustomization or HelmRelease. It never asks to change an object's settings; those still change by pull request. The server refuses Secrets, PVCs and the system's, Flux's and the agents' namespaces, limits how often it acts, and posts a notice on the issue or pull request. It ran with `actions.dryRun: true` first, when it only posts "Dry run: would have ..." notices and logs, e.g. on issue #265, and now acts. Set it back to `true` in both apps to make it only post and log what it would do again. With the actions on, keep the chart's `admissionPolicy.enabled`, which holds the server's patches and deletes to those actions in the API server and needs Kubernetes 1.30 or later. An app's own `config.actions.deniedNamespaces` replaces the chart's list, so it must still name `kube-system`, `flux-system`, `vault`, `external-secrets` and `kyverno`. `bin/ci-apps.sh` checks all of this.

### Voters application

The voters application is the `voters` app in `target-cluster/apps/inputs/apps.yaml` and `local-cluster/apps/inputs/apps.yaml`, from the [voters](https://github.com/pc-dae-voters/voters) repository's `main` branch. Change the app's `sourceBranch` to use another branch, on the EKS cluster it is used for the infrastructure too.

On the EKS cluster, the app's `infra` deploys its AWS infrastructure, its VPC, peered with the EKS cluster's, RDS PostgreSQL database, data volume and manager VM, the `Terraform` objects in the voters repository's `infra/aws/flux` folder, applied by tofu-controller. The mac-k8s apps ResourceSet creates the `voters` GitRepository and `voters-infra` Kustomization in `flux-system`, see the mac-k8s README's App infrastructure. The app deploys the API and web UI, at `https://voters.<ingress domain>`, and the `voters-debug` pod, with `psql`, using the database at `voters-db.<ingress domain>`, a CNAME in the ingress domain's private hosted zone. Its `voters-api` image is on Docker Hub, pushed by the voters repository's `bin/build-images.sh`. The data is not loaded by Flux, run the voters repository's `bin/setup-aws.sh`, which uploads the data to the manager VM and runs the loaders there, see the voters README.

On the kind cluster, the app deploys PostgreSQL, the API and web UI, at `https://voters.kubernetes.local.internal`, and a Job that loads a subset of the data, generating 1000 people, see the voters repository's `deploy/kind/README.md`. The app's `votersRegistry` is `docker.io/paulcarltondae`, where the voters repository's CD pushes the images, and each image has its own tag, e.g. `votersApiImageTag`, as a release only pushes the images it changed, with `votersImageTag` the tag of any image without one, [#433](https://github.com/pc-dae-gitops/aws-eks-voters/issues/433). The nodes pull them through the kind cluster's docker.io pull-through cache, the `mirror` extra, which keeps them when the cluster is recreated. The kind cluster's local registry, `localhost:5001`, the voters manifests' default `votersRegistry`, is not a cache, it only has the images pushed to it, e.g. by the voters repository's `bin/build-images.sh` to try a change, and `bin/ci-apps.sh` doesn't allow it in `apps.yaml`. With a corporate registry, set `votersRegistry` to `<CORP_REGISTRY>/paulcarltondae`, or `<CORP_MIRROR>/paulcarltondae` with a mirror. Add `voters.kubernetes.local.internal` to `/etc/hosts`.

On both clusters the database's user is `voters` and its password is `VOTERS_PGPASSWORD`, set it in your bash profile, `deploy-apps.sh` writes it to Vault. RDS doesn't allow `/`, `@`, `"` or spaces in it:

```bash
export VOTERS_PGPASSWORD=...
```

### Observability

The kind cluster runs the [observability](https://github.com/pc-dae/observability) repository's charts, the `otel`, `mimir`, `loki`, `tempo` and `grafana` apps in `local-cluster/apps/inputs/apps.yaml`, from its `main` branch:

| App | Deploys | URL |
| --- | --- | --- |
| `otel` | The otel-node, otel-cluster and otel-gateway OpenTelemetry collectors. The gateway sends the cluster's Prometheus format metrics to Mimir, `http://mimir-gateway.mimir.svc/otlp`, its container logs and Kubernetes events to Loki, `http://loki.loki.svc:3100/otlp`, and the traces the voters apps send it, on the `gateway-collector` Service's ports 4317 and 4318, to Tempo, `http://tempo.tempo.svc:4318`. New Relic and Splunk are off | |
| `mimir` | A monolithic Mimir, one process, `-target=all`, with filesystem storage, 14 days' retention on a 10Gi volume of mac-k8s's `local-node` storage class, see [Mimir's storage](#mimirs-storage) and the observability repository's [`mimir/README.md`](https://github.com/pc-dae/observability/blob/main/mimir/README.md#monolithic-mode) | `https://mimir.kubernetes.local.internal/prometheus/api/v1/query?query=up`, Mimir's Prometheus API, it has no UI |
| `loki` | A monolithic, single binary, Loki, 7 days' retention on a 10Gi volume | `https://loki.kubernetes.local.internal`, the Loki components' status |
| `tempo` | A single binary Tempo, 72h retention on a 10Gi volume, see the observability repository's [`tempo/README.md`](https://github.com/pc-dae/observability/blob/main/tempo/README.md) | Grafana's Explore, with the Tempo data source, it has no UI of its own |
| `grafana` | Grafana, with the Mimir, the default, Loki and Tempo data sources and the observability repository's dashboards | `https://grafana.kubernetes.local.internal` |

They are the charts' single instance modes, with smaller requests and limits than the charts' defaults, and one otel gateway, so they fit on the Mac, see [Memory](#memory).

Set `GRAFANA_ADMIN_PASSWORD` in your bash profile, see [Secrets](#secrets), add the host names to `/etc/hosts`, see [DNS](#dns), then run `deploy-apps.sh`, which writes the Grafana admin password to Vault. Log in to Grafana as `admin`. The charts are in a public repository, so no GitHub token is needed for them. To turn on New Relic or Splunk, set the otel app's `otelNewRelic` or `otelSplunk` config to `"true"` and add its `newrelic-key` or `splunk-hec-token` secret, see the mac-k8s README.

Both clusters use Mimir as the only metrics store, there is no `victoria-metrics` app. The otel-node and otel-cluster collectors keep `targets.victoriametrics` on, it makes them send their Prometheus format metrics to the gateway, and otel-cluster scrapes Mimir's and Loki's own metrics, its `backends`. The New Relic Comparison dashboards use MetricsQL, so they only work with VictoriaMetrics. `bin/ci-apps.sh` checks that a kind cluster's `mimir` releases set `mode: monolithic`, and render the `mimir` StatefulSet and no HelmRelease of the distributed `mimir-distributed`, and that it has no `victoria-metrics` app. The kind cluster's Mimir is the chart's monolithic mode, the EKS cluster's its distributed mode. The EKS cluster's observability apps, in `target-cluster/apps/inputs/apps.yaml`: the otel gateway sends the node and cluster collectors' Prometheus format metrics to Mimir, `http://mimir-gateway.mimir.svc/otlp`, and its logs and events to Loki, and Grafana's default data source is Mimir, with its VictoriaMetrics data source turned off.

#### Tracing

The voters apps send OpenTelemetry traces, from voters image 1.2.0, when their app's `votersTracing` config is `"true"`, see the voters repository's `deploy/tracing` and its README's Tracing section. Both clusters' voters apps set it: the apps send their spans with OTLP to the otel gateway, `http://gateway-collector.otel.svc:4318`, whose `targets.tempo` sends them to the `tempo` app, and Grafana's Tempo data source, `datasources.tempo`, uid `tempo`, shows them and links each span to its pod's logs in Loki. In Grafana's Explore, choose the Tempo data source and search for a `service.name`, `voters-api`, `sim-api`, `election-manager` or `sim-manager`. voters-api and sim-api trace every request their caller didn't decide on, `votersTraceRatio`, default `1.0`, and the Go programs 10% of their ticks and simulated ballots, `votersTickTraceRatio`, default `0.1`. New Relic APM, `votersNewRelic`, and the gateway's `targets.newrelic.traces` stay off. `bin/ci-apps.sh` checks that `votersTracing` is a string, and that with `"true"` the cluster has a `tempo` app, the gateway sends traces to it and Grafana has its data source.

#### Mimir's storage

The kind cluster's Mimir keeps its volume on mac-k8s's `local-node` storage class, `monolithic.storage.storageClass`, on the node's own disk in Docker Desktop's VM, not `standard` or `hostpath`, which are on the Mac in `$KIND_DATA_DIR/storage`. Mimir's filesystem bucket stores a checksum in each file's `user.thanos.objstore.sha256sum` extended attribute, and Docker Desktop's file sharing doesn't support extended attributes. On `standard`, every attempt to ship a block failed, so no block was compacted or deleted after the 14 days' retention, the volume grew until it was full, and `KubePodLogErrors` fired, [#290](https://github.com/pc-dae-gitops/aws-eks-voters/issues/290). mac-k8s's `kind-cluster.sh` creates `local-node`, on new clusters and existing ones, see [pc-dae-gitops/mac-k8s#157](https://github.com/pc-dae-gitops/mac-k8s/issues/157). A `local-node` volume is lost when the kind cluster is recreated, as the `standard` ones start empty then too. `bin/ci-apps.sh` checks that a kind cluster's monolithic Mimir uses `local-node`, and that the chart renders it.

A volume claim's storage class can't be changed, so moving an existing Mimir to `local-node` means deleting its StatefulSet and its `data-mimir-0` PVC, which loses its metrics, and letting Flux create them again, see #290. The release sets `monolithic.storage.persistentVolumeClaimRetentionPolicy.whenDeleted: Delete`, the observability mimir chart 0.3.0 or later, so deleting the StatefulSet deletes its PVC too, and the orchestrator's `cluster-action`, which can delete a StatefulSet but not a PVC, does it without a human. It also means any deletion of the StatefulSet loses Mimir's metrics. `bin/ci-apps.sh` checks it, and that the chart renders it.

### Image updates

Flux image automation, [`local-cluster/flux/image-automation.yaml`](local-cluster/flux/image-automation.yaml), keeps the images the clusters' apps pin at their latest releases, [#409](https://github.com/pc-dae-gitops/aws-eks-voters/issues/409): each voters image's tag in the voters apps, e.g. `votersApiImageTag`, one policy per image, named after it, so each tag only moves when that image is published, [#433](https://github.com/pc-dae-gitops/aws-eks-voters/issues/433), the arc-runners releases' `runnerImage` and the `claude-orchestrator` releases' `imageTag`, in both `apps.yaml` files. Only the kind cluster runs it, the EKS cluster gets the same versions from the same files. Its image-reflector-controller lists each image's tags on Docker Hub every 30 minutes, and each `ImagePolicy` picks the latest x.y.z release, filtered with `^[0-9]+\.[0-9]+\.[0-9]+$`, so never a pull request build's pre-release tag, e.g. `1.3.0-claude-issue-48-...`, or `latest`, and only in the pinned major version, its semver range `<major>.x`, e.g. `1.x` for the voters images and `0.x` for arc-runner and claude-orchestrator. A new release must work with the apps' current configuration, a change that breaks it is a new major version, which the automation never picks: raise that pin, the configuration with it, and the policy's range in a pull request of its own.

image-automation-controller writes the versions at the setter markers, comments such as `# {"$imagepolicy": "flux-system:voters:tag"}`, and pushes the commit straight to `main`, [#411](https://github.com/pc-dae-gitops/aws-eks-voters/pull/411#pullrequestreview-6572919532), where Flux deploys it and the CI workflow checks it, e.g. that every voters image has the tag and the orchestrator image loads its chart's config. A release that fails those checks is already deployed, so the CI run on `main` is the place to look when one does. It pushes as its own GitHub App, so that only it can bypass the pull request rule. The automation rewrites the whole `apps.yaml` files with kyaml, which removes blank lines and puts one space before a comment, so the files are written that way and `.yamllint.yaml` allows it, and `bin/ci-image-automation.sh` fails when Flux's setters would change anything other than the pinned versions. Before it can push:

1. Create a GitHub App, e.g. `pc-dae-flux-image-updates`, with no webhook and only the Repository permission **Contents: read and write**, GitHub adds Metadata: read-only itself, and install it on `pc-dae-gitops` for this repository only.
2. Add the App to the bypass list of the default branch's ruleset, **Default branch: reviewed pull requests**, in Settings > Rules > Rulesets, with the bypass mode **Always**, so it can push to `main` without a pull request. The ruleset's other rules still apply, e.g. no force pushes, and the automation only fast-forwards `main`.
3. Set its App ID and private key in your bash profile, e.g. `.bash_creds.sh`, and run mac-k8s's `bin/secrets.sh`, which writes them to Vault as `github-image-automation`, with `GITHUB_MGMT_ORG` as the account it is installed on, so no installation ID is needed, see [pc-dae-gitops/mac-k8s#230](https://github.com/pc-dae-gitops/mac-k8s/issues/230):

   ```bash
   export GITHUB_FLUX_AUTOMATION_APP_ID=...
   export GITHUB_FLUX_AUTOMATION_APP_PRIVATE_KEY="$(cat .../pc-dae-flux-image-updates.<date>.private-key.pem)"
   ```

The `github-image-automation` ExternalSecret in `flux-system` then syncs within 5 minutes. Until then it, the `image-updates` GitRepository and the ImageUpdateAutomation aren't ready, and nothing is pushed. To check it on the kind cluster:

```bash
flux get images repository -n flux-system
flux get images policy -n flux-system
flux get images update -n flux-system
```

The charts the apps install mostly come from Git, the observability charts from pc-dae/observability's `main` and the others from mac-k8s's `main`, so they need no automation. Image automation can also update a Helm chart's version where the chart is in an OCI registry, an `ImageRepository` and `ImagePolicy` for the chart and a marker on the HelmRelease's `chart.spec.version` or the OCIRepository's `ref.tag`, but not a chart in an HTTP Helm repository, whose HelmRelease takes a semver range in `chart.spec.version` instead, e.g. `1.x`, which helm-controller follows without a commit.

### Alerts

Alerts become issues on this repository for the Claude agent, see mac-k8s's [`alerts/README.md`](https://github.com/pc-dae-gitops/mac-k8s/blob/main/alerts/README.md). Grafana, and Flux, send each alert to this repository as a `repository_dispatch` event, and `.github/workflows/alerts.yaml`, a copy of mac-k8s's `alerts/config-repo-workflow.yaml`, calls mac-k8s's `alert-issues` workflow, which opens an issue labelled `alert` and `claude`, comments while the alert fires and closes it when it resolves. It runs on this repository's runner scale set, on the kind cluster.

Both clusters' Grafana alert, each on its own telemetry. The `grafana` apps in `local-cluster/apps/inputs/apps.yaml` and `target-cluster/apps/inputs/apps.yaml` turn on the grafana chart's GitHub contact point, `alerting.github`, see the observability repository's `grafana/README.md`. It sends the alerts whose `cluster` label is the cluster's `clusterName`, `voters`, and those without one, to this repository. It authenticates as the `pc-dae-claude-mon` GitHub App, which has only Contents read and write and is installed on `pc-dae-gitops`: External Secrets Operator mints an installation token from the App's private key every 30 minutes, limited to Contents write on this repository. Before deploying the app:

- Set the App's credentials in your bash profile, `deploy-apps.sh` writes the private key to Vault, as the app's `github-alerts-app` secret:

  ```bash
  export GITHUB_CLAUDE_MON_APP_ID=...
  export GITHUB_CLAUDE_MON_APP_PRIVATE_KEY="$(cat .../pc-dae-claude-mon.<date>.private-key.pem)"
  export GITHUB_CLAUDE_MON_APP_INSTALL_ID=...
  ```

- Run `setup.sh` in `local-cluster` or `target-cluster`. It writes the App ID and installation ID to the cluster's `cluster-config`, as `claudeMonAppId` and `claudeMonAppInstallId`, from `GITHUB_CLAUDE_MON_APP_ID` and `GITHUB_CLAUDE_MON_APP_INSTALL_ID`, the same way it writes `dnsSuffix`, and Flux substitutes them in the app's release values. They aren't secret, and the chart doesn't render until they're numbers. This needs mac-k8s's `resources/cluster-config.yaml` to have them, see [pc-dae-gitops/mac-k8s#66](https://github.com/pc-dae-gitops/mac-k8s/issues/66). Until then, `setup.sh` drops them from `flux/cluster-config.yaml` when it rewrites it.

Then run `deploy-apps.sh` for the cluster. Each app also turns on the chart's alert rules, `alerting.rules`, see the observability repository's [`grafana/README.md`](https://github.com/pc-dae/observability/blob/main/grafana/README.md#alert-rules): Grafana-managed rules for crash looping, unready and image pull failing pods, OOM kills, Deployments, StatefulSets and DaemonSets short of replicas, failed Jobs, unready nodes, full, pending and failed volumes, and metrics that stop arriving, and the Flux rules, `FluxReconciliationFailure` and `FluxReconciliationStuck`, for a Flux object that stays not Ready, e.g. a Kustomization waiting on `DependencyNotReady`, which Flux's own alerts miss as it sends no error event. They query the default data source, Mimir on both clusters, and keep the `cluster` label, so the notification policy above sends their alerts here. The chart's logs rules, `KubePodLogErrors` and `KubePodLogWarnings`, query Loki and fire for a container that logged more error or warning lines than `alerting.rules.logs`' `count` in `window`, for `for`. The EKS cluster lowers them from the chart's 10 and 100 lines to 1 error line and 10 warning lines in 5 minutes, so we see some alerts for testing. The container and node CPU and memory rules, `KubeContainerCPUHigh`, `KubeContainerMemoryHigh`, `KubeNodeCPUHigh` and `KubeNodeMemoryHigh`, fire when usage is above `alerting.rules.resources`' `percent` for `for`. The kind cluster uses the chart's defaults for both, except `KubeNodeMemoryHigh` at 90%, as its single node normally runs at over 80% memory. The EKS cluster sets them explicitly, at the chart's defaults for now, 75% CPU and 70% memory for 1 minute, so they can be tuned here. To check they work, look under Alerting > Alert rules in Grafana for the Kubernetes folder, then run a pod that keeps crashing, e.g. `kubectl run crashloop --image=busybox --restart=Always -- false`, which should open an `alert` issue here after about 20 minutes, and delete it with `kubectl delete pod crashloop`, which should close the issue.

## Destroy

For Docker Kubernetes, reset the Kubernetes cluster using the Docker Dashboard.

For kind, run `kind-cluster.sh --delete`. The local registry and mirror containers are retained so that cached images can be reused, remove them using `docker rm -f kind-registry $(docker ps -aq --filter name=kind-mirror-)`.

## CI

The CI workflow, `.github/workflows/ci.yaml`, runs on pull requests and pushes to `main`, on this repository's runner scale set, `pc-dae-gitops-aws-eks-voters-runners`, the `pc-dae-gitops-aws-eks-voters-local-runners` app in `local-cluster/apps/inputs/apps.yaml`. The `RUNNER_PREFIX` Actions variable, the repository's or else the organisation's, picks the cluster, as it does for the Claude agent's and the alerts workflow's jobs: unset or `local`, the kind cluster's scale set, otherwise `<prefix>-pc-dae-gitops-aws-eks-voters-runners`, e.g. `aws-pc-dae-gitops-aws-eks-voters-runners`, the EKS cluster's, in `target-cluster/apps/inputs/apps.yaml`. A job whose scale set no cluster runs stays queued until GitHub cancels it after 24 hours. `bin/ci-changes.sh` works out what a change touches and the workflow runs the checks for it, a change to the CI scripts or workflow runs them all:

| Check | Runs when | Script |
| --- | --- | --- |
| YAML parses with `yq` and passes `yamllint`, with the rules in `.yamllint.yaml` | YAML under `local-cluster`, `target-cluster` or `resources` changes | `bin/ci-yaml.sh` |
| Each nr-agent release's `logs.excludeLines` drop sample info, debug, trace and probe lines in each log format the clusters have and keep the warn, error and unlevelled ones, matched with Python's `re`, issue #405 | An `apps/inputs/apps.yaml` or `flux/cluster-config.yaml` changes | `bin/ci-apps.sh` |
| The `newrelic` app's `tf-vars` secret has `account_id`, `api_key` and `github_token`, each an environment variable, never a value, issue #405 | An `apps/inputs/apps.yaml` or `flux/cluster-config.yaml` changes | `bin/ci-apps.sh` |
| No two apps share a namespace. An app's `infra` has a `path`, no `source.sourceSecret`, pc-dae-gitops/mac-k8s#233, and `dependsOn` the Kustomization that deploys tofu-controller, `tofu-controller` on a kind cluster, `core-eks` on the EKS cluster, and its manifests, at `infra.path` in its source repository, build with `kubectl kustomize`, have a value for every variable after the `<app>-infra` Kustomization's substitution, the cluster-config, the `tf-config` when the cluster has one, `appName`, `nameSpace` and `sourceBranch`, and pass `kubeconform`, issue #405 | An `apps/inputs/apps.yaml` or `flux/cluster-config.yaml` changes | `bin/ci-apps.sh` |
| Only the `cd-*` apps have the `dockerhub-credentials` secret or set `runner.buildkit.enabled`. Only kind clusters' apps, `kindCluster: "true"`, set `runner.cache.enabled`, the chart's persistent hostPath cache, and not the `cd-*` apps, and a release with it renders the cache's hostPath volume, `cache-permissions` init container and `GOMODCACHE`. Only kind clusters' Claude agent apps, `claude-*`, may set `targetReader.enabled`, it is optional, #400, the EKS target's read-only AWS credentials and kubeconfig, and a release with it mounts them read only as files, with `AWS_SHARED_CREDENTIALS_FILE`, `AWS_CONFIG_FILE` and `TARGET_KUBECONFIG`, and no AWS key in its environment. Every `claude-*` app has the `claude-grafana-viewer-token` secret in `runner.envFromSecrets`, read from Vault with `external: true` at the `remoteKey` of a Viewer account, with `secretName` `claude-grafana-viewer-token` and `secretKey` `GRAFANA_SERVICE_ACCOUNT_TOKEN`, in a `./grafana/grafana` release's `serviceAccountTokens` in the same cluster, which is `apps/<grafana app>/<secret>`, a `pushed: true` secret of that app, #330, and when an app has a `pushed: true` secret and is rendered, or with `MAC_K8S_DIR` set, mac-k8s's `deploy-apps.sh` and apps ResourceSet know the marker, pc-dae-gitops/mac-k8s#179, and `CLAUDE_AGENT_GRAFANA_URL`, with `customCA` and `CLAUDE_AGENT_GRAFANA_CA_FILE` for an `https` one, and its rendered runner container has them. Every release of the observability `./newrelic/nr-agent` chart sets `logs.excludeNamespaces`, without `kube-system`, `local-path-storage`, `flux-system`, `cert-manager`, `external-secrets`, `kyverno`, `reloader`, `traefik`, `vault`, `consul`, `arc-*`, `cd-*` or `claude-*`, and a `logs.namespaces`, when set, has them all, so New Relic's log alerts cover them, #405. Once any `claude-*` app has New Relic access, #405, every one does: a `claude-newrelic-api-key` secret whose `NEW_RELIC_API_KEY` is a `${...}` reference to an environment variable, never the key, and whose `CLAUDE_AGENT_NEWRELIC_ACCOUNT_ID` is digits or a `${...}` reference, that secret in `runner.envFromSecrets`, and `CLAUDE_AGENT_NEWRELIC_REGION`, `US` or `EU`, in `runner.extraEnv`, which doesn't also set the account ID. On a cluster that isn't kind, each sets `AWS_REGION` and its namespace is in `local-cluster/flux/eks-config.yaml`'s `claude_agent_namespaces`, which names no other namespace. There is at most one `claude-orchestrator` app in a cluster, its `config.runnerPrefix` is `local` on a kind cluster and, on a cluster that isn't kind, the prefix every `claude-*` app's `runnerScaleSetName` starts with, e.g. `aws`, not `local`, and when rendered, or with `MAC_K8S_DIR` set, mac-k8s's chart declares `config.runnerPrefix`, as a server without it would manage every repository whatever `RUNNER_PREFIX` says. Its GitHub App's ID and private key are environment variables, and its `config.repositories` name only `claude-*` apps' namespaces. Its `config.actions.enabled` and `config.actions.dryRun`, when set, are booleans. With the actions on, its `admissionPolicy.enabled` isn't `false`, its own `config.actions.deniedNamespaces` still name `kube-system`, `flux-system`, `vault`, `external-secrets` and `kyverno`, and when rendered, or with `MAC_K8S_DIR` set, mac-k8s's chart declares `config.actions`. On a cluster with it every `claude-*` app's release sets `sessionStore.enabled`, at its Service's URL, for a namespace in its `config.repositories`, and the rendered runner container has `CLAUDE_AGENT_SESSION_STORE_URL` and the session store token's mount. On a cluster without it, none sets `sessionStore.enabled`. Every release of the observability repository's `./grafana/grafana` chart turns on `alerting.github.enabled` and `alerting.rules.enabled`, so both clusters' alerts raise issues here. No app's config or release values use the kind cluster's local registry, `localhost:5001`, and the voters apps set `votersRegistry`. On a cluster that isn't kind, a distributed Loki, the observability `./loki/loki` chart with `mode: distributed`, sets CPU and memory requests for each component in `scaling.distributed.<component>.resources`, so its pods aren't BestEffort and starved of CPU on a busy node, and each component's rendered workload has them. On every cluster, kind's too, each arc-runners release sets `runner.env.printLogToStdout: "0"`, and its rendered runner container has `ACTIONS_RUNNER_PRINT_LOG_TO_STDOUT` `"0"`: the chart's default prints the runner's diagnostic log to stdout, and Loki counts its INFO lines that contain "error" as errors, so long jobs fired `KubePodLogErrors` for their runner pods, #118 and #295. Each arc-runners release's values, with their `${...}` variables substituted from the cluster's `flux/cluster-config.yaml`, are rendered with `helm template` against mac-k8s's `local-cluster/apps/arc-runners/chart` at `main`, with the upstream gha-runner-scale-set chart, and validated with `kubeconform`. Each release of a chart in an app's source repository, e.g. the observability apps', is rendered the same way against that repository at the app's `sourceBranch`, with the upstream charts its HelmReleases install, and validated with `kubeconform`, and its in-cluster service URLs must be in one of the cluster's apps' namespaces. Each release of a chart in mac-k8s from an app without a `sourceGitHubRepo`, the apps ResourceSet's default source, e.g. the `claude-orchestrator`, `consul` and `arc-controller` apps', is rendered the same way against mac-k8s at `main`, and the chart must exist there. On a kind cluster, each release of the observability `./mimir/mimir` chart sets `mode: monolithic`, and when rendered has the `mimir` StatefulSet and `mimir-gateway` Service and no HelmRelease of `mimir-distributed`, which an observability `main` older than the mimir chart's 0.2.0 renders whatever `mode` says, and no app is `victoria-metrics` or releases the `./victoria-metrics/victoria-metrics` chart. Each monolithic release of the observability `./mimir/mimir` chart keeps `GOMEMLIMIT`, `monolithic.goMemLimitPercentage`, the chart's 85% by default, at least 5 points below Grafana's KubeContainerMemoryHigh threshold, 70% of the memory limit, as the Go GC lets the heap grow to it, #281, and at least 512MiB below it, of `monolithic.resources.limits.memory`, the chart's 2Gi by default, as its working set also holds its page cache, #368, and when rendered the `mimir` StatefulSet's `GOMEMLIMIT` is that percentage of its memory limit. On a kind cluster, each release of the observability `./grafana/grafana` chart sets `grafana.persistence.enabled: true`: on the chart's emptyDir, Grafana's database, with its alert state, was lost each time its pod restarted, so the alerts firing then never sent their resolved notifications and their issues were never closed, #268. Each release of the observability `./tempo/tempo` chart keeps its `GOMEMLIMIT`, `goMemLimitPercentage`, at least 5 points below KubeContainerMemoryHigh's threshold, as for Mimir, and when rendered the upstream chart's `tempo` StatefulSet's `GOMEMLIMIT` is that percentage of its memory limit. A voters app's `votersTracing` is the string `"true"` or `"false"`, and with `"true"` its `votersOtelEndpoint` is in an otel gateway app's namespace, the cluster has a `tempo` app, and every otel gateway release sets `targets.tempo.enabled` and every grafana release `datasources.tempo.enabled`, at a `tempo` app's namespace, #321. An app's `deploy.preScript` and `deploy.postScript` are `bin/apps/*.sh` scripts, tracked by git with mode `100755`, that pass `shellcheck`, and `deploy` has no other keys, pc-dae-gitops/mac-k8s#207 | An `apps/inputs/apps.yaml`, `flux/cluster-config.yaml`, `local-cluster/flux/eks-config.yaml` or `bin/apps/` script changes | `bin/ci-apps.sh` |
| `bin/apps/grafana-post.sh`, the grafana app's post-deploy script, deletes the Vault secret of a PushSecret's `apps/<app>/<name>` remoteKey and asks the PushSecret to sync again only when the secret exists and isn't `managed-by: external-secrets`. It leaves External Secrets' own secrets, missing ones and other paths alone, adds `VAULT_SECRETS_PREFIX`, changes nothing without the PushSecret CRD, and fails on other Vault errors, #397 | A `bin/apps/` script, an `apps/inputs/apps.yaml`, `flux/cluster-config.yaml` or `local-cluster/flux/eks-config.yaml` changes, or a `bin/ci-*.sh` script | `bin/ci-grafana-post-test.sh` |
| The apps a cluster has commented out, with `apps: []` followed by a commented out `#    apps:` list, restored as their comment says, pass the same checks. The App IDs left empty for you to fill in get test numbers. The grafana app's GitHub alerting, in the restored or the live apps, renders a `GithubAccessToken` generator with the cluster-config's App IDs and Contents write on this repository only, and one contact point, `github-<GitHubRepo>`, sending to this repository's dispatches API, with the cluster's `clusterName` routed to it. When it turns on `alerting.rules`, the rendered rules have at least one rule, none paused or with its own contact point, every metrics query on the rules' data source, which the chart provisions, every logs query on `alerting.rules.logsDatasource`, default `loki`, a provisioned Loki data source, the `KubePodLogErrors` and `KubePodLogWarnings` rules use the `alerting.rules.logs` thresholds the apps set, and the `KubeContainerCPUHigh`, `KubeContainerMemoryHigh`, `KubeNodeCPUHigh` and `KubeNodeMemoryHigh` rules' `for`, query threshold and summary use the `alerting.rules.resources` percentages and pending periods the apps set. When the otel app's `otel-cluster` release sends to `targets.victoriametrics` and the cluster has the voters app, `otel-cluster` scrapes the voters app's namespace with `podAnnotationScrape`, and the rendered collector config has a `kubernetes-pods` job in the `prometheus/victoriametrics` receiver, on the namespaces and at the interval it sets, with that receiver in the `metrics/victoriametrics` pipeline | An `apps/inputs/apps.yaml` or `flux/cluster-config.yaml` changes | `bin/ci-apps-restored.sh` |
| Every arc-runners release's `runnerScaleSetName`, in both clusters' apps, including the commented out ones, is unique, as GitHub registers a scale set by name, e.g. the kind cluster's `claude-*` and the EKS cluster's `aws-claude-*`. Every kind cluster scale set has an `aws-` one on the EKS cluster, as `RUNNER_PREFIX` `aws` moves every job to the prefixed scale sets, e.g. the alerts workflow's `alert-issues` job to `aws-pc-dae-gitops-aws-eks-voters-runners`, and a job for one that doesn't exist waits until it times out | An `apps/inputs/apps.yaml` or `flux/cluster-config.yaml` changes | `bin/ci-runner-scale-sets.sh` |
| Every arc-runners release, in both clusters' apps, including the commented out ones, uses the same `paulcarltondae/arc-runner` tag, so every runner scale set runs the latest image mac-k8s publishes, and that tag is published on Docker Hub, so the scale sets' pods can pull it | An `apps/inputs/apps.yaml` or `flux/cluster-config.yaml` changes | `bin/ci-runner-image.sh` |
| Every image a pc-dae-voters/voters app deploys, `${votersRegistry}/<image>:${<setting>}` in the app's `sourcePath`, rendered with `kubectl kustomize` from its `sourceBranch`, is published on Docker Hub at the tag it gets: its own setting, e.g. `votersApiImageTag`, or else `votersImageTag`, which it falls back to, [#433](https://github.com/pc-dae-gitops/aws-eks-voters/issues/433), so a tag is only raised once the voters repository's CD has pushed that image. A `votersRegistry` that isn't Docker Hub, `docker.io/<account>`, is skipped | An `apps/inputs/apps.yaml` or `flux/cluster-config.yaml` changes | `bin/ci-voters-images.sh` |
| Every `claude-orchestrator` release, in both clusters' apps, including the commented out ones, pins `imageTag` to the same `x.y.z` release and doesn't set `image`, as mac-k8s's chart defaults it to `latest`, and that tag is published on Docker Hub, `paulcarltondae/claude-orchestrator`, so Flux never deploys an image mac-k8s's CD hasn't pushed yet, #296, and isn't older than the `appVersion` of mac-k8s's chart on its main branch, which Flux deploys, so the chart never renders configuration the image refuses, #338. CI passes `--base`, the change's base, so that last check fails only when the change alters a release's `imageTag` or `image`, or adds or removes a release, and otherwise prints a warning and passes: the pin pull requests the mac-k8s agent's issues start catch up with mac-k8s, and the check held up unrelated pull requests each time mac-k8s raised the chart's version, #363. Raise it once `docker buildx imagetools inspect paulcarltondae/claude-orchestrator:<version>` succeeds | An `apps/inputs/apps.yaml` or `flux/cluster-config.yaml` changes | `bin/ci-orchestrator-image.sh` |
| The pinned `claude-orchestrator` image loads the config mac-k8s's chart renders for it. Flux renders the chart from mac-k8s's `main` but runs the image at the pinned `imageTag`, so a chart change can send a config the pinned server rejects: mac-k8s#170's chart added `config.actions.allowed` and `config.actions.kinds`, the 0.8.0 server exited on `actions has unknown keys`, and every Helm upgrade of the release failed and rolled back, #320. The check renders mac-k8s `main`'s chart with each release's values, finds the mac-k8s commit that released the `imageTag`, the first whose `images/claude-orchestrator/VERSION` is it, and loads the config with that commit's `claude_orchestrator.config.load`, as the server does when it starts | An `apps/inputs/apps.yaml` or `flux/cluster-config.yaml` changes | `bin/ci-orchestrator-config.sh` |
| A repository with `merge: true` in a `claude-orchestrator` app's `config.repositories` passes `merge-on-approval: false` to mac-k8s's `claude-agent.yaml` in its `.github/workflows/claude.yaml` on `main`, read from raw.githubusercontent.com, so the server and the agent's merge job never both merge. Its `merge` is the same in both clusters' apps, and a server with a `merge: true` repository has `dryRun: false`. This repository's own `claude.yaml`, from the checkout, only passes `merge-on-approval: false` when the server has `merge: true` for it, otherwise nothing would merge its pull requests. Another repository that passes it before `merge: true` is set here is a warning, as it switches over first. Each server's `config.mergeWaitMinutes`, how long it waits for an approved commit's runs before giving up on the merge, is, when set, a whole number of at least 60, the chart's default, and the same in both clusters, unset counting as 60. Both set 240: at 60, the merges of #299 and #301 gave up while their Claude reviewer runs were only queued for a runner, #320, until pc-dae-gitops/mac-k8s#165 keeps waiting for queued runs | An `apps/inputs/apps.yaml`, `flux/cluster-config.yaml` or `local-cluster/flux/eks-config.yaml` changes, or `.github/workflows` | `bin/ci-orchestrator-merge.sh` |
| Flux image automation, `local-cluster/flux/image-automation.yaml`: one `ImageUpdateAutomation`, `Setters`, that checks out the cluster's `GitHubBranch` of a GitRepository for this repository and pushes to it, the GitRepository authenticating as the automation's own GitHub App, with the secret of an ExternalSecret in the file reading `github-image-automation` from Vault, and whose `policySelector` selects every `ImagePolicy`. Every `ImagePolicy` uses an `ImageRepository` in the file, `filterTags` `^[0-9]+\.[0-9]+\.[0-9]+$` and a semver range `<major>.x`. Every arc-runners release's `runnerImage`, `claude-orchestrator` release's `imageTag` and voters app's image tag, e.g. `votersApiImageTag`, has the marker of its image's policy, its `votersImageTag` has none, every policy is named after its image, every marker names a policy in the file and every policy has one, and each pin is an x.y.z release in its policy's range, a whole image marker's at the `ImageRepository`'s image. With Flux's own code, image-automation-controller at the version the cluster runs, each policy picks the latest x.y.z release in its range from sample tags, and the setters change only the marked lines, so the automation's commits don't reformat the files, [#409](https://github.com/pc-dae-gitops/aws-eks-voters/issues/409) | An `apps/inputs/apps.yaml`, `flux/cluster-config.yaml`, `local-cluster/flux/image-automation.yaml` or `bin/ci-image-automation/` changes | `bin/ci-image-automation.sh` |
| `actionlint`. Every job's `runs-on`, evaluated with GitHub's own expression evaluator, `@actions/expressions`, is one of `.github/actionlint.yaml`'s labels with `RUNNER_PREFIX` unset, empty or `local`, and `<prefix>-` that label with `RUNNER_PREFIX` set, e.g. `aws` | `.github/workflows`, `.github/actionlint.yaml` or `bin/ci-runs-on` changes | `bin/ci-runs-on-test.sh` |
| `.envrc`, sourced with bash next to a scratch mac-k8s clone, puts mac-k8s's `bin` first on `PATH`, once, ahead of an older copy of its scripts, with the rest of `PATH` in order and no empty entry. It calls `add_to_path --top` when mac-k8s's `bin/lib.sh` has it, and doesn't call an older `add_to_path`, which wouldn't move it up, #397 | `.envrc` or a `bin/ci-*.sh` script changes | `bin/ci-envrc-test.sh` |
| `markdownlint-cli2`, with the rules in `.markdownlint-cli2.yaml` | A Markdown file changes | |
| The kind cluster's configuration, `resources/kind.yaml`, rendered as mac-k8s's `kind-cluster.sh` does, with the extras `.envrc`'s `KIND_EXTRAS` lists, only uses variables `kind-cluster.sh` sets. It has one node, a control-plane, labelled `ingress-ready`, which maps ports 80 and 443 and mounts `/var/local-path-provisioner`, and `/var/local-host-data` with the `host-data` extra. Its KubeletConfiguration patches set `systemReserved.memory` and all of `evictionHard`'s thresholds, as setting it replaces kind's. See [Memory](#memory) | An `apps/inputs/apps.yaml` or `flux/cluster-config.yaml`, `resources/kind.yaml`, `resources/kind-extras` or `.envrc` changes | `bin/ci-kind-config.sh` |
| The kind cluster's apps, rendered with `bin/ci-apps.sh` and, for the Kustomize apps, e.g. voters, `kubectl kustomize`, fit in the node's allocatable memory: a 16GB Docker VM, `LOCAL_DOCKER_MEMORY`, less `resources/kind.yaml`'s `systemReserved` and `evictionHard` memory. This covers the pods that always run, the runner scale sets' listeners and a `LOCAL_CORE_MEMORY` estimate for mac-k8s's apps, with one CI, one Claude agent and one CD runner. Every runner pod requests and limits its memory. No CD runner pod, `cd-*`, requests more than the smallest Claude agent runner pod, `claude-*`, with their native sidecars, so a CD pod fits in the memory a finished agent run frees, [#328](https://github.com/pc-dae-gitops/aws-eks-voters/issues/328). It prints each pod's requests and limits. See [Memory](#memory) | An `apps/inputs/apps.yaml` or `flux/cluster-config.yaml`, `resources/kind.yaml`, `resources/kind-extras` or `.envrc` changes | `bin/ci-local-memory.sh` |
| `shellcheck` and the scripts' tests | `bin/ci-*.sh` changes | `bin/ci-changes-test.sh`, `bin/ci-apps-test.sh`, `bin/ci-runner-image-test.sh`, `bin/ci-voters-images-test.sh`, `bin/ci-kind-config-test.sh`, `bin/ci-local-memory-test.sh`, `bin/ci-orchestrator-merge-test.sh`, `bin/ci-orchestrator-image-test.sh`, `bin/ci-orchestrator-config-test.sh`, `bin/ci-image-automation-test.sh` |

Run the checks locally the same way, e.g. `bin/ci-yaml.sh` and `bin/ci-apps.sh`, they need `helm`, `yq`, `jq`, `python3`, `npm`, `kubectl`, `git` and `go`, and install the other tools they use into `~/.local/bin` with `bin/ci-tools.sh`, e.g. a8m's `envsubst` for `bin/ci-kind-config.sh`.

## AI Generation Disclosure

| Field | Value |
| --- | --- |
| AI Involvement | Edited: the Claude agent edits this README in its pull requests, e.g. the Claude orchestration server's section for issues #153, #167 and #230, and the Secrets section's note on new apps' Vault roles for issue #253, turning off the recovery actions' dry run for issue #266, the orchestrators' `mergeWaitMinutes` for issue #320, the tempo app and tracing for issue #321, and the check that the pinned orchestrator image reads its chart's config for issue #320, and the apps' deploy scripts for issue #382, and turning off the kind cluster's Claude agents' `targetReader` for issue #400, and Flux image automation for issue #409, pushing straight to `main` after the review of pull request #411 |
| AI Model | Claude Opus 5.5 (`claude-opus-5-5`) |
| AI Platform | Claude Code, through the Claude agent's GitHub Actions workflow |
| Human Accountable | Paul Carlton |
| Date of Generation | 23 December 2026, updated 31 December 2026 |
| Document Status | Draft v0.17 |
| Review Status | Unreviewed AI output |
| Classification | Internal |
| Intended Audience and Distribution Scope | The maintainers of pc-dae-gitops/aws-eks-voters and its related repositories |
| Personal Data | No |
| Known Limitations | The kind cluster's Claude orchestration server ran only in dry run before issue #167, and logged no actions, so its nudges, reruns and merges are first exercised with `dryRun: false`. The EKS cluster's server is configured the same but wasn't reachable to check. The other three repositories still merge with the agent's merge job until they switch over. The recovery actions API ran in dry run in the kind cluster, e.g. issue #265, and is checked by rendering mac-k8s's chart; its first real actions come with issue #266, and it hasn't been exercised in the EKS cluster. Flux image automation's setters and policies were checked with image-automation-controller v1.2.5's code, not run in the cluster before merging, so its first push to `main` is first seen once it merges and its GitHub App is set up |

## Input Document Register

| Ref | Title | Type | Author/Source | Date | Classification | How Used |
| --- | --- | --- | --- | --- | --- | --- |
| IDR-001 | Issue #167, "Orchestrator should be doing merge not Claude", and the pc-dae/observability run it links, 51859031727 | Conversation | pc-dae-gitops/aws-eks-voters, Paul Carlton | 25 December 2026 | Internal | The requirement that the orchestrator, not the agent's merge job, merges |
| IDR-002 | Issue #153 and its comments, and pull request #154 | Conversation | pc-dae-gitops/aws-eks-voters, Paul Carlton and the Claude agent | 23 December 2026 | Internal | The requirement that both clusters run the orchestrator, switched by `RUNNER_PREFIX` |
| IDR-003 | `images/claude-orchestrator`, `local-cluster/apps/claude-orchestrator/chart`, `bin/runner-prefix.sh`, `.github/workflows/claude-agent.yaml` and README | Source code | pc-dae-gitops/mac-k8s | 23 December 2026 | Internal | The server's configuration and how `RUNNER_PREFIX` moves the runners |
| IDR-004 | `local-cluster/apps/inputs/apps.yaml`, `target-cluster/apps/inputs/apps.yaml`, `bin/ci-apps.sh` | Configuration | pc-dae-gitops/aws-eks-voters | 23 December 2026 | Internal | The apps and checks the README describes |
| IDR-006 | Issue #230, "Orchestrator to perform recovery actions", pc-dae-gitops/mac-k8s#136 and pull request pc-dae-gitops/mac-k8s#138 | Conversation | pc-dae-gitops/aws-eks-voters and pc-dae-gitops/mac-k8s, Paul Carlton and the Claude agent | 26 December 2026 | Internal | The recovery actions API's guard rails and its `config.actions` values |
| IDR-007 | Issue #253, the `DatasourceError` alert for `KubeContainerCPUHigh`, and the kind cluster's `mimir` namespace, its SecretStore and ExternalSecrets, and mac-k8s's `bin/deploy-apps.sh` | Conversation | pc-dae-gitops/aws-eks-voters, the alert workflow; pc-dae-gitops/mac-k8s | 27 December 2026 | Internal | The cause, the missing `mimir` Vault role, and how `deploy-apps.sh` writes a namespace's role |
| IDR-008 | Issue #266, "Please submit a PR to turn off dry run for orchestrator actions", and issue #265's dry-run `cluster-action` notice | Conversation | pc-dae-gitops/aws-eks-voters, Paul Carlton and the Claude orchestration server | 27 December 2026 | Internal | The request to set `config.actions.dryRun: false` |
| IDR-009 | Issue #320, "Orchestrator merge actions and design", its comments, pull requests #299 and #301 and the orchestrator's merge comments on them, pc-dae-gitops/mac-k8s#165, #166, #170, #176 and #181, and the kind cluster's failed `claude-orchestrator` Helm upgrade | Conversation | pc-dae-gitops/aws-eks-voters, Paul Carlton, the Claude agent and the Claude orchestration server | 28 December 2026 | Internal | Why the merges gave up, the request to raise `mergeWaitMinutes`, and why the 0.8.0 server rejected mac-k8s `main`'s chart's config |
| IDR-010 | Issue #321, "Turn on tracing", raised from pc-dae-voters/voters#45, and pc-dae-voters/voters' `deploy/tracing`; pc-dae/observability's `tempo` chart, its `tempo/README.md`, and its otel gateway and grafana charts' traces settings | Conversation; Source code | pc-dae-gitops/aws-eks-voters, the Claude agent for Paul Carlton; pc-dae-voters/voters; pc-dae/observability | 28 December 2026 | Internal | The tempo app, the tracing settings and their defaults |
| IDR-011 | Issue #382, the `release-grafana` alert, Paul Carlton's comment asking for pre-deploy and post-deploy scripts, pc-dae-gitops/mac-k8s#207 and pull request pc-dae-gitops/mac-k8s#210, mac-k8s's `bin/deploy-apps.sh` | Conversation | pc-dae-gitops/aws-eks-voters and pc-dae-gitops/mac-k8s, Paul Carlton and the Claude agent | 29 December 2026 | Internal | The apps' `deploy` settings, the rules `deploy-apps.sh` applies to them, and the checks `bin/ci-apps.sh` adds |
| IDR-012 | Issue #400, "Monitoring of external secrets", the kind cluster's `claude-target` ExternalSecrets, mac-k8s's arc-runners chart `targetReader` and README, pc-dae-gitops/mac-k8s#219 and pc-dae/observability#68 | Conversation; Source code | pc-dae-gitops/aws-eks-voters, Paul Carlton; pc-dae-gitops/mac-k8s; pc-dae/observability | 30 December 2026 | Internal | Why the `claude-target` ExternalSecrets never synced, why the kind cluster's agents no longer need them, and the alert that now watches ExternalSecrets |
| IDR-013 | Issue #405, "Switch to New Relic", pc-dae/observability's `newrelic/README.md`, `newrelic/terraform/README.md` and `newrelic/nr-agent` chart, and pc-dae-voters/voters' `deploy/tracing` and README's Tracing section, and pc-dae-gitops/mac-k8s#226 and #227, the agents' `nr-query`, Paul Carlton's answer to include the platform namespaces' logs, and pc-dae-gitops/mac-k8s#229, tofu-controller on the kind cluster | Conversation; Source code | pc-dae-gitops/aws-eks-voters, Paul Carlton; pc-dae/observability; pc-dae-voters/voters; pc-dae-gitops/mac-k8s | 31 December 2026 | Internal | The move to New Relic, the `nr-agent` app's settings, the `newrelic-key` and `claude-newrelic-api-key` secrets, the agents' New Relic settings, the `newrelic` Terraform app and the alerts' GitHub token |
| IDR-014 | Issue #409, "Use Flux image automation", the kind cluster's FluxInstance and Flux controllers, fluxcd/image-automation-controller and fluxcd/image-reflector-controller v1.2.5's source, and Docker Hub's tags for `paulcarltondae/voters-api`, `arc-runner` and `claude-orchestrator` | Conversation; Source code | pc-dae-gitops/aws-eks-voters, Paul Carlton; fluxcd, <https://github.com/fluxcd/image-automation-controller> and <https://github.com/fluxcd/image-reflector-controller>; Docker Hub, <https://hub.docker.com/u/paulcarltondae> | 30 December 2026 | Internal | The request, the controllers the cluster runs, how the setters rewrite files and the policies pick tags, and the tags the policies must skip |
| IDR-005 | AI Training Data / General Knowledge | AI Training Data / General Knowledge | Anthropic | June 2026 | Public | GitHub Actions variables and the REST API |
