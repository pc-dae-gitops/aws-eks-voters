> **Confidentiality:** Internal
> **Document Status:** DRAFT - REVIEWED BY AI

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

Kind clusters use a local pull-through cache for Docker Hub. Docker Hub credentials are optional but give a higher pull rate limit. The `.envrc` sets `DOCKERHUB_USER` from `DOCKERREGISTRY` and `DOCKERHUB_TOKEN` from a `DOCKERHUB_CREDS` variable, so set a Docker Hub [personal access token](https://docs.docker.com/security/for-developers/access-tokens/) with read-only access in your bash profile.

```bash
export DOCKERHUB_CREDS=...
```

The observability apps in `local-cluster/apps/inputs/apps.yaml` take their secrets from environment variables too, e.g. `GRAFANA_ADMIN_PASSWORD` for the Grafana admin login.

```bash
export GRAFANA_ADMIN_PASSWORD=...
```

The Claude monitor app, see [Claude monitor](#claude-monitor), takes its GitHub App's ID and private key, the token for its alert webhook, any long random string, and the Claude Code OAuth token from environment variables.

```bash
export CLAUDE_MONITOR_APP_ID=...
export CLAUDE_MONITOR_APP_PRIVATE_KEY="$(cat ~/path/to/pc-dae-claude-monitor.private-key.pem)"
export CLAUDE_MONITOR_ALERTS_TOKEN=... # e.g. openssl rand -hex 32, once, then keep it
export CLAUDE_CODE_OAUTH_TOKEN=...
```

Other secrets are loaded into Vault by `secrets.sh` from JSON files in `resources/secrets`, the file path is the Vault secret name. These files are passed through `envsubst`, so reference environment variables set in your bash profile rather than putting secret values in them.

### DNS

Ingress host names are subdomains of `local_dns`, set in `.envrc`, which defaults to `kubernetes.local.internal`. Add the host names you use to `/etc/hosts`, e.g.

```text
127.0.0.1        vault.kubernetes.local.internal grafana.kubernetes.local.internal loki.kubernetes.local.internal victoria-metrics.kubernetes.local.internal voters.kubernetes.local.internal
```

`setup.sh` warns if `vault.${local_dns}` does not resolve.

### Certificate Authority

`setup.sh` first creates a CA certificate in `resources/CA.cer`, with its key in `resources/CA.key`, using `ca-cert.sh`. It adds the CA certificate to the macOS System keychain as a trusted root, prompting for an admin user name and password.

The CA is used by cert-manager to issue ingress certificates and, for kind clusters, as the Kubernetes cluster CA, so the API server and kubelet certificates are trusted too. The CA certificate is committed to your repository but the key is not, keep a secure backup of `resources/CA.key` if you want to reuse the CA on another machine.

## Deploy

Change into your configuration repository and do `direnv allow` to source the `.envrc` file.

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

The kind configuration is the `resources/kind.yaml` file in the mac-k8s repository. To change it, copy it to `resources/kind.yaml` in your configuration repository and edit it, it is passed through `envsubst` so it can reference environment variables. Extras can be overridden or added in the same way, in `resources/kind-extras`.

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

### Voters application

The voters application is the `voters` app in `target-cluster/apps/inputs/apps.yaml` and `local-cluster/apps/inputs/apps.yaml`, from the [voters](https://github.com/pc-dae-voters/voters) repository's `main` branch. Change the app's `sourceBranch` to use another branch, on the EKS cluster it is used for the infrastructure too.

On the EKS cluster, the app's `infra` deploys its AWS infrastructure, its VPC, peered with the EKS cluster's, RDS PostgreSQL database, data volume and manager VM, the `Terraform` objects in the voters repository's `infra/aws/flux` folder, applied by tofu-controller. The mac-k8s apps ResourceSet creates the `voters` GitRepository and `voters-infra` Kustomization in `flux-system`, see the mac-k8s README's App infrastructure. The app deploys the API and web UI, at `https://voters.<ingress domain>`, and the `voters-debug` pod, with `psql`, using the database at `voters-db.<ingress domain>`, a CNAME in the ingress domain's private hosted zone. Its `voters-api` image is on Docker Hub, pushed by the voters repository's `bin/build-images.sh`. The data is not loaded by Flux, run the voters repository's `bin/setup-aws.sh`, which uploads the data to the manager VM and runs the loaders there, see the voters README.

On the kind cluster, the app deploys PostgreSQL, the API and web UI, at `https://voters.kubernetes.local.internal`, and a Job that loads a subset of the data, generating 1000 people, see the voters repository's `deploy/kind/README.md`. The app's `votersRegistry` is `docker.io/paulcarltondae`, where the voters repository's CD pushes the images, and `votersImageTag` is the release. The nodes pull them through the kind cluster's docker.io pull-through cache, the `mirror` extra, which keeps them when the cluster is recreated. The kind cluster's local registry, `localhost:5001`, the voters manifests' default `votersRegistry`, is not a cache, it only has the images pushed to it, e.g. by the voters repository's `bin/build-images.sh` to try a change, and `bin/ci-apps.sh` doesn't allow it in `apps.yaml`. With a corporate registry, set `votersRegistry` to `<CORP_REGISTRY>/paulcarltondae`, or `<CORP_MIRROR>/paulcarltondae` with a mirror. Add `voters.kubernetes.local.internal` to `/etc/hosts`.

On both clusters the database's user is `voters` and its password is `VOTERS_PGPASSWORD`, set it in your bash profile, `deploy-apps.sh` writes it to Vault. RDS doesn't allow `/`, `@`, `"` or spaces in it:

```bash
export VOTERS_PGPASSWORD=...
```

### Observability

The kind cluster runs the [observability](https://github.com/pc-dae/observability) repository's charts, the `otel`, `victoria-metrics`, `loki` and `grafana` apps in `local-cluster/apps/inputs/apps.yaml`, from its `main` branch:

| App | Deploys | URL |
| --- | --- | --- |
| `otel` | The otel-node, otel-cluster and otel-gateway OpenTelemetry collectors. The gateway sends the cluster's Prometheus format metrics to VictoriaMetrics, `http://vmsingle-vm.victoria-metrics.svc:8428/api/v1/write`, and its container logs and Kubernetes events to Loki, `http://loki.loki.svc:3100/otlp`. New Relic and Splunk are off | |
| `victoria-metrics` | The VictoriaMetrics operator and a single node VMSingle, 14 days' retention on a 10Gi volume | `https://victoria-metrics.kubernetes.local.internal/vmui/` |
| `loki` | A monolithic, single binary, Loki, 7 days' retention on a 10Gi volume | `https://loki.kubernetes.local.internal`, the Loki components' status |
| `grafana` | Grafana, with the VictoriaMetrics, the default, and Loki data sources and the observability repository's dashboards | `https://grafana.kubernetes.local.internal` |

Set `GRAFANA_ADMIN_PASSWORD` in your bash profile, see [Secrets](#secrets), add the host names to `/etc/hosts`, see [DNS](#dns), then run `deploy-apps.sh`, which writes the Grafana admin password to Vault. Log in to Grafana as `admin`. The charts are in a public repository, so no GitHub token is needed for them. To turn on New Relic or Splunk, set the otel app's `otelNewRelic` or `otelSplunk` config to `"true"` and add its `newrelic-key` or `splunk-hec-token` secret, see the mac-k8s README.

### Claude monitor

The kind cluster runs the Claude monitor, the `claude-monitor` app in `local-cluster/apps/inputs/apps.yaml`, with mac-k8s's `local-cluster/apps/claude-monitor/chart`, see mac-k8s's `images/claude-monitor/README.md`. It watches the cluster, the Kubernetes API and Flux, and the alerts sent to its `/alerts` webhook, and raises issues on this repository, labelled `claude`, for the Claude agent to fix, as the `pc-dae-claude-monitor` GitHub App. It closes an issue when its problem clears. Run only one monitor per cluster.

1. Create the `pc-dae-claude-monitor` GitHub App in `pc-dae-gitops`: webhook off, repository permissions Issues: Read and write and Metadata: Read-only, nothing else. Install it on this repository only and generate a private key.
2. Set `CLAUDE_MONITOR_APP_ID`, `CLAUDE_MONITOR_APP_PRIVATE_KEY`, `CLAUDE_MONITOR_ALERTS_TOKEN` and `CLAUDE_CODE_OAUTH_TOKEN` in your bash profile, see [Secrets](#secrets), then run `deploy-apps.sh`, which writes them to Vault.
3. Check it: `flux get helmreleases -n claude-monitor` is ready, and `kubectl -n claude-monitor logs deploy/claude-monitor` shows `starting the Claude monitor` and `tracking` lines, with no errors from GitHub. `kubectl -n claude-monitor exec deploy/claude-monitor -- claude-monitor -poll -config /etc/claude-monitor/config.yaml` lists what it sees.

To test it end to end, deploy something that crash loops, `kubectl create deployment crash --image=busybox -- false`. An issue labelled `claude` and `claude-monitor` appears on this repository after about a minute. Delete the deployment, `kubectl delete deployment crash`, and the issue is closed about a minute later.

## Destroy

For Docker Kubernetes, reset the Kubernetes cluster using the Docker Dashboard.

For kind, run `kind-cluster.sh --delete`. The local registry and mirror containers are retained so that cached images can be reused, remove them using `docker rm -f kind-registry $(docker ps -aq --filter name=kind-mirror-)`.

## CI

The CI workflow, `.github/workflows/ci.yaml`, runs on pull requests and pushes to `main`, on this repository's runner scale set, `pc-dae-gitops-aws-eks-voters-runners`, the `pc-dae-gitops-aws-eks-voters-local-runners` app in `local-cluster/apps/inputs/apps.yaml`. `bin/ci-changes.sh` works out what a change touches and the workflow runs the checks for it, a change to the CI scripts or workflow runs them all:

| Check | Runs when | Script |
| --- | --- | --- |
| YAML parses with `yq` and passes `yamllint`, with the rules in `.yamllint.yaml` | YAML under `local-cluster`, `target-cluster` or `resources` changes | `bin/ci-yaml.sh` |
| Only the `cd-*` apps have the `dockerhub-credentials` secret or set `runner.buildkit.enabled`. No app's config or release values use the kind cluster's local registry, `localhost:5001`, and the voters apps set `votersRegistry`. Each arc-runners release's values, with their `${...}` variables substituted from the cluster's `flux/cluster-config.yaml`, are rendered with `helm template` against mac-k8s's `local-cluster/apps/arc-runners/chart` at `main`, with the upstream gha-runner-scale-set chart, and validated with `kubeconform`. Each release of another mac-k8s chart, e.g. the `claude-monitor` app's `local-cluster/apps/claude-monitor/chart`, is rendered the same way against mac-k8s at `main` and validated with `kubeconform`. Each release of a chart in an app's source repository, e.g. the observability apps', is rendered the same way against that repository at the app's `sourceBranch`, with the upstream charts its HelmReleases install, and validated with `kubeconform`, and its in-cluster service URLs must be in one of the cluster's apps' namespaces | An `apps/inputs/apps.yaml` or `flux/cluster-config.yaml` changes | `bin/ci-apps.sh` |
| `actionlint` | `.github/workflows` changes | |
| `markdownlint-cli2`, with the rules in `.markdownlint-cli2.yaml` | A Markdown file changes | |
| `shellcheck` and the scripts' tests | `bin/ci-*.sh` changes | `bin/ci-changes-test.sh`, `bin/ci-apps-test.sh` |

Run the checks locally the same way, e.g. `bin/ci-yaml.sh` and `bin/ci-apps.sh`, they need `helm`, `yq`, `jq`, `python3`, `npm` and `git`, and install the other tools they use into `~/.local/bin` with `bin/ci-tools.sh`.
