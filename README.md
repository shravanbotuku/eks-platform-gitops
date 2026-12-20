# eks-platform-gitops

> Work in progress. The root chart and Karpenter are written but not yet synced to a cluster.
> Nothing here is a measured result yet.

Platform services, policies and tenancy for a multi-team EKS platform, deployed by ArgoCD. This is the second
repo of a three-repo project:

| Repo | Layer |
|---|---|
| `eks-platform-infra` | Cloud and cluster: network, EKS, nodes, identity, ArgoCD bootstrap |
| `eks-platform-gitops` (this repo) | Platform services, policies, tenancy, ArgoCD ApplicationSets |
| `eks-platform-apps` | Demo applications, image pipeline, per-environment settings |

ArgoCD, installed by the infra repo, watches this repo and keeps the cluster in line with it. How that works
is in [docs/platform.md](docs/platform.md). The repo holds no account, cluster or network identifiers: the
infra repo passes those in as Helm values to the root chart.

## Layout (planned parts not built yet)

```
root/                 root app: one ArgoCD Application per platform service
projects/             platform AppProject
platform/<service>/   values for each service; charts come from upstream at a pinned version
platform/config/      NodePools, EC2NodeClass, StorageClasses, IngressClasses, ClusterSecretStore
policies/             Kyverno ClusterPolicies and CLI tests
charts/tenant/        namespace bundle: labels, quota, LimitRange, NetworkPolicy, RBAC
charts/app/           golden-path application chart
tenants/              one onboarding file per app, with a JSON schema
tenantsets/           ApplicationSets over tenants/
docs/                 onboarding guide
```

## Checks on every pull request

- `yamllint` on all YAML
- `helm lint` and `kubeconform` on every chart, rendered
- `gitleaks` for secrets, with an extra rule that blocks AWS account IDs
- `actionlint` and `zizmor` on the workflow files

All GitHub Actions are pinned to a full commit SHA. Repository settings are listed in [docs/repo-settings.md](docs/repo-settings.md).

## License

MIT
