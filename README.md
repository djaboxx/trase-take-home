# Trase take-home: observable EKS + Argo CD demo

Terraform provisions a small EKS cluster and bootstraps Argo CD. Argo CD then reconciles a small
nginx demo app (Service, probes, limits, HPA, NetworkPolicy, hardening) from `gitops/workloads/demo-app`.

```
terraform/            VPC + EKS (community modules), vpc-cni with NetworkPolicy, metrics-server, Argo CD + Application
gitops/workloads/     Everything Argo CD syncs (Kustomize): demo-app
scripts/              Evidence scripts: capture-state, netpol-test, load-test (write to evidence/)
tests/                Static manifest checks; terraform/tests has plan-time variable tests
.github/workflows/    CI: manifest checks, kustomize render, shellcheck, terraform fmt/validate/test
docs/observability.md Where to look, plus the alert/SLO proposal
evidence/             Timestamped output from the scripts (committed after a real run)
```

## Versions

| Component | Version | Notes |
|---|---|---|
| Terraform | >= 1.7 (tested 1.10.5) | |
| aws provider | ~> 5.95 | |
| helm provider | ~> 2.17 | |
| terraform-aws-modules/vpc | ~> 5.16 | |
| terraform-aws-modules/eks | ~> 20.31 | |
| EKS | 1.31 | variable `kubernetes_version` |
| argo-cd chart | 7.7.11 | `argocd_chart_version` |
| argocd-apps chart | 2.0.2 | renders the Application |
| demo image | `nginxinc/nginx-unprivileged:1.27.3-alpine@sha256:9e72…` | tag + digest |

Exact provider builds are locked in `terraform/.terraform.lock.hcl`.

## What the modules create and what I changed

- **VPC module**: VPC, 2 private + 2 public subnets across 2 AZs, internet gateway, **one** shared NAT
  gateway (cost), route tables, ELB subnet tags.
- **EKS module**: control plane, cluster IAM role, KMS key for secrets, IAM OIDC provider (IRSA), managed node group
  (`t3.medium`, 2–3 nodes) with its node role, security groups, CloudWatch log group, access entries.
- **My settings**: access entries only (no `aws-auth`); API endpoint restricted to `api_allowed_cidrs`
  (`0.0.0.0/0` is rejected by validation); IMDSv2 required with hop limit 1; `vpc-cni` addon with
  `enableNetworkPolicy=true`; `metrics-server` managed addon (plus a node security group rule for its 10251/tcp port, which the
  module's recommended rules do not open; without it the metrics API stays unavailable and the HPA cannot scale); api/audit/authenticator control-plane logs.
- **Argo CD**: Helm release (ClusterIP, UI via port-forward) plus an `argocd-apps` release that registers
  the `demo-app` Application with automated sync, prune and self-heal.

Configurable: `region`, `cluster_name`, `kubernetes_version`, `node_instance_types`, `node_capacity_type`,
`node_min_size`/`node_desired_size`/`node_max_size`, `az_count`, `vpc_cidr`, `gitops_repo_url`, `gitops_revision`.

`gitops/` is deliberately not under `.github/`: that directory is only for GitHub's own config (workflows).
Argo CD pulls `gitops/workloads/demo-app` from the repo by path, so it stays at the top level. GitHub Actions
is used for CI checks only; delivery remains Terraform (bootstrap) plus Argo CD (reconcile).

## Prerequisites and assumptions

A reasonably recent `kubectl` (scripts create pods from manifests so they also work with older clients, but the cluster is 1.31).
AWS credentials in the environment (SSO/profile; none are stored in the repo), `terraform`, `aws`,
`kubectl`, `jq`. The repo must be pushed somewhere the cluster can clone (public HTTPS URL assumed;
a private repo needs a repository credential, which I did not add). On Apple Silicon use a native arm64 Terraform: the x86_64 build runs the 725 MB AWS provider under Rosetta and
hits Terraform's 60 s plugin start timeout. If the region is at its VPC quota (default 5), set another `region`
(this run used `us-east-1`; adjust the region in the destroy checks below). Local Terraform state is used
and is git-ignored; use an S3 backend for shared work. The identity running Terraform becomes cluster admin.
The Terraform role needs broad EC2/EKS/IAM/KMS/Logs permissions; scope it with a permission boundary in a real account.

## Setup

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars   # set api_allowed_cidrs (your /32) and gitops_repo_url
terraform init
terraform plan -out tfplan                     # review
terraform apply tfplan                         # ~15 min
$(terraform output -raw kubeconfig_command)
kubectl -n argocd get applications             # demo-app should be Synced/Healthy
```

Applied resources (64 added, 0 changed, 0 destroyed): `evidence/terraform-state-list.txt` (`terraform state list` taken from
the pre-destroy state backup) and `evidence/terraform-resources.txt` (the same 64 reconstructed from the apply log).
Teardown: `evidence/cleanup-confirmation.txt` (state empty; no cluster, NAT, VPC, EBS, EIP, log group or IAM left in
us-east-1; the two KMS keys are in AWS's mandatory pending-deletion window).

## Destroy

```bash
kubectl -n demo delete pod --all --ignore-not-found     # optional
cd terraform && terraform destroy
# confirm: no cluster/NAT/EBS/log groups left
aws eks list-clusters --region us-west-2
aws ec2 describe-nat-gateways --region us-west-2 --filter Name=state,Values=available,pending
```

## GitOps demonstration

1. `scripts/capture-state.sh` records the synced commit (`.status.sync.revision`), the running image
   and the `config-version` annotation.
2. Change `config-version` in `deployment.yaml` and `configmap.yaml` (v1 → v2), commit, push.
3. Within ~3 min (default poll) Argo CD syncs; the Deployment rolls; re-run `capture-state.sh` and compare the revision.
   `kubectl -n argocd get application demo-app -o jsonpath='{.status.sync.revision}'` must equal `git rev-parse HEAD`.

Result (2026-12-08 UTC): before, Argo CD revision `a8df7c6`, `config-version` v1 (`evidence/state-20261208T052424Z.txt`).
Pushed `684b893` (v1 to v2) at 05:44:37; Argo CD synced it by itself, finished at 05:44:55 (about 18 s, no manual
sync), and rolled the pods; revision `684b893`, `config-version` v2, Synced/Healthy
(`evidence/state-20261208T054524Z.txt`).

Evidence notes: a first capture at 05:23:16Z failed in its events and logs sections because the local `kubectl`
was 1.16 (no `--prefix`, cannot sort events); it was removed and re-captured at 05:24:24Z with kubectl 1.31.
The `## warning events` sections do contain real warnings, left in on purpose and all explained: `FailedScheduling`,
`InvalidDiskCapacity` and Argo CD `FailedMount` (cache sync timeouts) are from node/add-on start-up about 40 min
earlier; `Unhealthy` readiness failures are the first load run's new pods starting (connection refused until
nginx listens); `FailedGetResourceMetric` right after the v2 push is the HPA waiting for metrics from the
freshly rolled pods.

## Security controls

- **NetworkPolicy** (`networkpolicy.yaml`): default-deny ingress for the `demo` namespace and one allow:
  only pods labelled `access=demo-app` in the same namespace may reach app pods on TCP 8080.
  **CNI**: Amazon VPC CNI with the network policy agent enabled (`enableNetworkPolicy=true`, needs
  nodes on a recent kernel, which AL2023 satisfies). Policies are enforced in the node eBPF agent.
- **Pod hardening**: namespace enforces Pod Security `restricted`; non-root uid 101, read-only root FS,
  all capabilities dropped, no privilege escalation, seccomp RuntimeDefault, no ServiceAccount token mounted.
- **Image**: pinned by tag and digest.
- **Node/API**: IMDSv2 hop limit 1, API CIDR allow-list, KMS secrets encryption, short-lived IAM tokens for Helm.
- **Test**: `scripts/netpol-test.sh` runs one labelled (expect `HTTP_OK`) and one unlabelled client
  (expect `HTTP_BLOCKED`) and saves `evidence/netpol-test.txt`.

Still open: no egress policy; no image signature verification (cosign + admission policy);
no secret store (the app has no secrets; External Secrets/Secrets Manager would be next);
no ingress/TLS (ClusterIP only, tests run in-cluster); Argo CD runs with defaults and its admin
account; no Argo CD project restrictions; the Argo CD namespace has no NetworkPolicy.

## Load test and scaling

`scripts/load-test.sh` starts a `load-probe` pod (permitted client) that samples the Service every 15 s,
and a `load-gen` pod running 16 parallel `wget` loops against `http://demo-app` for 240 s, then removes
the load and samples until replicas return to the minimum. Output: `evidence/load-test.tsv` and
`evidence/hpa-events.txt`.

HPA: CPU utilization target 50% of the 50m request, min 2, max 8, scale-up up to +4 pods/30 s,
scale-down stabilization 60 s (shortened from 300 s so scale-in is visible). Replica count is owned by the
HPA (no `replicas` in the Deployment). The 8-pod ceiling is 1600m CPU limit and 8 × 50m requests, which
fits two `t3.medium` nodes; no Cluster Autoscaler/Karpenter is installed, so this demo scales pods only.

### Results (us-east-1, 2 x t3.medium, 4 generator pods x 16 `wget` loops, 240 s)

Run 1 (`evidence/load-test-run1-generator-limited.tsv`) did **not** scale: one generator pod, capped at 500m CPU,
held the two nginx pods at 50-51% of request, inside the HPA's 10% tolerance (it scales above about 55%). The cause
was the generator, not the HPA, so the script now runs `GENERATORS=4` pods.

Run 2 (`evidence/load-test.tsv`, HPA events in `evidence/hpa-events.txt`, all UTC):

| Event | Time | Replicas |
|---|---|---|
| Baseline, CPU 2% of request | 05:25:14 | 2 |
| Load starts (about) | 05:25:15 | 2 |
| First scale-up (CPU 120% vs 50% target) | 05:25:48 (about 35 s) | 2 to 5 |
| Peak (max) | 05:26:33 | 8 |
| Load eases as pods are added (CPU 35-38%) | 05:27-05:29 | 8 to 6 |
| Scale-in after load removed | 05:34:34-05:35:34 | 5, 3, 2 |

Interpretation: CPU/request is very sensitive because the request is only 50m and nginx serving a static page is cheap,
so a modest load gives >100% utilization and the HPA reaches the 8-pod ceiling within about 80 s. Scale-in follows
the configured 60 s stabilization window and 2-pods-per-30 s policy, and ends back at the minimum.
Availability: 12 of 13 sampled requests through the Service returned 200; one probe returned FAIL at 05:27:34
(8 replicas, generators saturating the two small nodes, 3 s client timeout). Not diagnosed further; treat it as a
brief blip under saturation, not as proof of zero downtime.

Caveat on the table: the local machine was heavily loaded, so some `kubectl` samples were delayed (gaps at 05:28:39 to
05:30:49 and to 05:36:19) and the script was interrupted before its final step. The HPA event log above is the
authoritative cluster-side timeline.

## Observability

See [docs/observability.md](docs/observability.md).

## Costs and limits

Approximate us-west-2 on-demand: EKS control plane $0.10/h, 2 × t3.medium ~$0.083/h, NAT gateway
~$0.045/h plus data: about $0.30/h, i.e. ~$7/day. Run for hours, then destroy. Spot nodes via `node_capacity_type`.
Limits: single NAT (AZ failure takes out egress), no node autoscaling, no ingress, local state.

## Tests

```bash
python3 -m venv .venv && .venv/bin/pip install pyyaml
.venv/bin/python tests/validate_manifests.py   # manifest invariants
cd terraform && terraform init -backend=false && terraform fmt -check -recursive && terraform validate
terraform test                                 # variable validation rules (no AWS calls)
```

## Known gaps

no Prometheus/Grafana; no ingress/TLS; no egress policy;
no image signing; CI runs static checks only (no apply); Argo CD tracks a branch rather than a signed tag.
