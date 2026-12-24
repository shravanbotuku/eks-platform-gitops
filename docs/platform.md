# How the platform is deployed

The infra repo installs ArgoCD and creates one Application, `root`, pointing at the `root/` chart here.
Everything else in the cluster comes from this repo.

## Layout

```
root/        the only thing ArgoCD points at: one template per platform service, plus the projects
platform/    one folder per service (values only), config/ for NodePool and EC2NodeClass, kyverno-policies/,
             database/ for the users inside the databases
charts/      our own charts for teams: tenant (guardrails per app) and app (the golden-path chart)
tenants/     one file per team app; adding a file onboards the app
docs/        how things work and why
```

The rule: `root/` is what runs, `platform/` is how each service is configured, `charts/` and `tenants/` are
for teams.

## The root chart (app of apps)

`root/` is a Helm chart whose templates are ArgoCD objects. ArgoCD renders it, creates them, and each
Application then deploys its own service. Adding a service is adding one template to `root/templates/`.

The infra repo passes six required values: `environment`, `region`, `clusterName`, `vpcId`, `karpenterNodeRole`
and `karpenterInterruptionQueue`, and optional ones: `gitopsRevision` (below); `loadBalancerCidrs` and `imageRegistry` (see
[onboarding.md](onboarding.md)); `databases` (see [database.md](database.md)); `domains` (the environment's DNS zone), `webAclArn`, `accessLogsBucket`,
`internalBalancerSecurityGroup`, `dashboardsBalancerSecurityGroup` and `argocdGithubLogin` (see [ingress-dns-secrets.md](ingress-dns-secrets.md)). `root/values.schema.json`
makes the six required and rejects any other key, so a typo fails the render instead of producing a
half-configured platform. This repo holds no cluster, network or account identifiers.

| Template | Wave | Creates | From |
|---|---|---|---|
| `platform-project.yaml` | -1 | the `platform` AppProject | the template itself |
| `karpenter.yaml` | 0 | Karpenter (CRDs and controller) in `kube-system` | upstream chart 1.15.5, values in `platform/karpenter/` |
| `external-secrets.yaml` | 1 | External Secrets in `external-secrets` | upstream chart 2.15.0, values in `platform/external-secrets/` |
| `kyverno.yaml` | 1 | Kyverno in `kyverno` | upstream chart 3.10.0 (Kyverno 1.20.0), values in `platform/kyverno/` |
| `aws-load-balancer-controller.yaml` | 2 | AWS Load Balancer Controller in `kube-system` | upstream chart 3.8.0, values in `platform/aws-load-balancer-controller/` |
| `external-dns.yaml` | 2 | ExternalDNS in `external-dns` (only where the environment has a zone) | upstream chart 1.24.0, values in `platform/external-dns/` |
| `platform-config.yaml` | 3 | NodePool, EC2NodeClass, storage classes, ingress classes, secret store, ArgoCD address | `platform/config/` |
| `kyverno-policies.yaml` | 3 | the admission policies | `platform/kyverno-policies/` |
| `monitoring.yaml` | 4 | Prometheus, Alertmanager, Grafana in `monitoring` | upstream kube-prometheus-stack 96.9.1, values in `platform/monitoring/` |
| `databases.yaml` | 5 | Users and schemas inside the applications' databases, in `database-setup`; nothing while there is no database | `platform/database/` |
| `tenants.yaml` | -1 and 5 | the `tenants` project, and an ApplicationSet that reads `tenants/` and deploys one bundle per application | `charts/tenant/`, `charts/app/` |

Every platform Application syncs automatically, prunes what is removed from Git, and reverts manual changes
(self-heal). It also uses server-side apply, because some CRDs are too large for client-side apply.

## Environments

Each environment (dev, qa, prod) is a separate cluster with its own ArgoCD, and all of them read this repo.
The `environment` value selects the settings:

- **Per-environment values:** a service can add `platform/<service>/values-<environment>.yaml` next to its
  `values.yaml`. It is loaded after the shared file, only when it exists. Today none exist. The NodePool's
  capacity types are chosen by environment inside `platform/config/values.yaml`.
- **Which version each environment follows:** `gitopsRevision` is the branch or tag of this repo that every
  Application of that cluster reads. It defaults to `main`, which is what dev uses.

### Adding an environment

1. In the infra repo, fill in `params/<env>/terraform.tfvars` for the roots the environment needs (`network`,
   `cluster` and `argocd`; `database` for `loan-review`'s database; `dns` for web addresses) and apply them. The image
   registry is shared: all environments use the one in dev.
2. Set `create_root_application = true` in its `argocd` settings. The new ArgoCD then reads `root/` with its own values.
3. Pin it to a release tag with `gitops_revision`.
4. Add `<env>: true` under `environments` in the tenant files, and a `values-<env>.yaml` for each service in the
   deploy repositories.

The secrets an environment needs are created by hand, once: see
[ingress-dns-secrets.md](ingress-dns-secrets.md#secrets).

### Promoting a change

dev follows `main`, so a merge reaches dev at once. qa and prod are meant to follow a tag. After dev has shown the
change works, tag this repo (for example `v0.2.0`), set `gitops_revision` in qa's `argocd` settings to that tag and
apply, then prod's later. The infra repo uses that one setting for the root Application and passes it on as
`gitopsRevision`, so every Application moves together. Rolling back is setting the previous tag.

This pins this repository only. The services' settings come from `main` of the deploy repositories, one file per
environment.

## Sync waves

A sync wave orders the objects of one sync. ArgoCD does not check the health of an `Application` object by default,
so the root would create the next wave without waiting. The infra repo adds that health check back when it installs
ArgoCD: the root now waits for each wave's Applications to be healthy before it creates the next.

The price: one unhealthy Application holds back every wave after it. For example, Grafana waiting for its login
secret keeps the `tenants` ApplicationSet from being created. Look for the first Application that is not healthy.

Two settings still help on a fresh cluster:

- `SkipDryRunOnMissingResource` on the resources whose CRDs another Application installs;
- a retry policy on every Application (10 tries, backoff from 10 seconds up to 3 minutes).

## Karpenter

[Karpenter](https://karpenter.sh) watches for pods that cannot be scheduled, launches an EC2 instance that
fits them, and removes nodes that are empty or under-used. It runs on the two tainted system nodes, because it
cannot run on nodes it manages.

- **CRDs:** the upstream chart ships them in its `crds/` folder. Helm itself never upgrades that folder, which
  is why Karpenter's docs suggest a separate CRD chart for Helm users. ArgoCD renders the chart and applies
  everything, CRDs included, on every sync, so they follow the controller version without the second chart.
  This is read from the ArgoCD docs and is checked on the real cluster at the rebuild (see Verification).
  Note the Application has no deletion finalizer, so deleting it leaves the CRDs, and their NodePools, in place.
- **Identity:** the controller's AWS permissions come from EKS Pod Identity, bound by the infra repo to the
  service account `kube-system/karpenter`. The release name and `serviceAccount.name` keep that name.
- **NodePool `general`:**
  - Capacity types per environment: dev and qa use spot and on-demand, prod on-demand only.
  - arm64 and amd64, categories c, m, r and t, small and medium sizes.
  - Limit of 8 vCPU and 32 GiB, below the lab account's quotas.
  - Consolidation `WhenEmptyOrUnderutilized` after 1 minute, one node at a time.
  - Nodes expire after 7 days and get at most 24 hours to drain.
- **EC2NodeClass `general`:**
  - 30 pods per node, because Karpenter does not know about prefix delegation and would allow 8 to 11 on a small one.
  - Pinned AL2023 AMI alias; bumping the alias is a PR, and Karpenter replaces the nodes as drifted.
  - IMDSv2 only, with hop limit 1.
  - Encrypted 20 GiB gp3 root volume.
  - Subnets and security groups found by the `karpenter.sh/discovery` tag the infra repo sets.
- **Controller requests** (100m CPU, 256Mi memory) are starting values for small system nodes. They are not
  measurements yet.

## Verification

The platform has been running in `dev` since 23 December 2026. Timings and problems are in the
[rebuild log](https://github.com/shravanbotuku/eks-platform-infra/blob/main/docs/runbooks/rebuild-log.md). A box is ticked only when that exact check has a recorded result:

- [ ] Fresh sync of all Applications to Healthy
- [ ] The Karpenter CRDs are installed by the Application (`kubectl get crd | grep karpenter`)
- [ ] A test Deployment forces a node launch: pod Pending to Running, node Ready, instance type and capacity type
- [ ] Consolidation removes the node after the Deployment is deleted
- [ ] The controller's scoped IAM conditions allow a real launch
