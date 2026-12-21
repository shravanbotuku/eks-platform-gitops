# How the platform is deployed

The infra repo installs ArgoCD and creates one Application, `root`, pointing at the `root/` chart here.
Everything else in the cluster comes from this repo.

## The root chart (app of apps)

`root/` is a Helm chart whose templates are ArgoCD Applications, one per platform service. ArgoCD renders
it, creates those Applications, and each of them then deploys its own service. Adding a service is adding one
template to `root/templates/`.

The infra repo passes six values to it: `environment`, `region`, `clusterName`, `vpcId`, `karpenterNodeRole`
and `karpenterInterruptionQueue`. `root/values.schema.json` makes all six required and rejects any other key,
so a typo fails the render instead of producing a half-configured platform. This repo holds no cluster,
network or account identifiers.

| Application | Wave | Deploys | From |
|---|---|---|---|
| `platform-projects` | -1 | the `platform` AppProject | `projects/` |
| `karpenter` | 0 | Karpenter CRDs and controller in `kube-system` | upstream charts 1.15.5, values in `platform/karpenter/` |
| `platform-config` | 3 | NodePool and EC2NodeClass `general` | `platform/config/` |

Every platform Application syncs automatically, prunes what is removed from Git, and reverts manual changes
(self-heal). It also uses server-side apply, because some CRDs are too large for client-side apply.

## Sync waves and their limit

A sync wave orders the Applications the root creates. ArgoCD 1.8 removed the health check for the
`Application` kind, so the root does not wait for the Karpenter Application to be healthy before it creates
`platform-config`. It only waits for the Application object to exist. On a fresh cluster, `platform-config`
can try to sync before the Karpenter CRDs exist. Two settings cover this:

- `SkipDryRunOnMissingResource` on the NodePool and EC2NodeClass, so a missing CRD does not fail the dry run;
- a retry policy on every Application (10 tries, backoff from 10 seconds up to 3 minutes).

The cleaner fix is to restore the Application health check in ArgoCD's `argocd-cm`, which lives in the infra
repo. Until then, retries make the first sync converge.

## Karpenter

[Karpenter](https://karpenter.sh) watches for pods that cannot be scheduled, launches an EC2 instance that
fits them, and removes nodes that are empty or under-used. It runs on the two tainted system nodes, because it
cannot run on nodes it manages.

- **CRDs:** installed from the separate `karpenter-crd` chart, so ArgoCD upgrades them together with the
  controller. Helm never upgrades a chart's `crds/` folder. The controller chart uses `skipCrds`. The CRDs carry
  `Prune=false,Delete=false`: deleting a CRD would delete every NodePool and NodeClaim with it.
- **Identity:** the controller's AWS permissions come from EKS Pod Identity, bound by the infra repo to the
  service account `kube-system/karpenter`. The release name and `serviceAccount.name` keep that name.
- **NodePool `general`:**
  - Capacity types per environment: dev and qa use spot and on-demand, prod on-demand only.
  - arm64 and amd64, categories c, m, r and t, small and medium sizes.
  - Limit of 8 vCPU and 32 GiB, below the lab account's quotas.
  - Consolidation `WhenEmptyOrUnderutilized` after 1 minute, one node at a time.
  - Nodes expire after 7 days and get at most 24 hours to drain.
- **EC2NodeClass `general`:**
  - Pinned AL2023 AMI alias; bumping the alias is a PR, and Karpenter replaces the nodes as drifted.
  - IMDSv2 only, with hop limit 1.
  - Encrypted 20 GiB gp3 root volume.
  - Subnets and security groups found by the `karpenter.sh/discovery` tag the infra repo sets.
- **Controller requests** (100m CPU, 256Mi memory) are starting values for small system nodes. They are not
  measurements yet.

## Verification

Not run yet. Results from the first real sync will be recorded here, with measured numbers only:

- [ ] Fresh sync of all Applications to Healthy
- [ ] A test Deployment forces a node launch: pod Pending to Running, node Ready, instance type and capacity type
- [ ] Consolidation removes the node after the Deployment is deleted
- [ ] The controller's scoped IAM conditions allow a real launch
