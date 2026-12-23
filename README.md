# eks-platform-gitops

> Work in progress. All platform services, policies and tenancy are written but not yet synced to a cluster.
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

## Layout

```
root/                 the only thing ArgoCD points at: one template per service, plus the project
platform/<service>/   values for each service; charts come from upstream at a pinned version
platform/config/      NodePool, EC2NodeClass, StorageClasses, IngressClasses, ClusterSecretStore, ArgoCD address
platform/database/    creates the users and schemas inside an application's database
platform/kyverno-policies/   Kyverno admission policies, with CLI tests
charts/tenant/        guardrails per app: namespace, quota, LimitRange, NetworkPolicies, RBAC, AppProject
charts/app/           golden-path application chart that passes every policy by default
tenants/              one file per application, listing its services, with a JSON schema
docs/                 how things work (platform, ingress, DNS and secrets, tenancy and policies)
```

## Checks on every pull request

- `yamllint` on all YAML
- `helm lint` and `kubeconform` on every chart, rendered with test values
- `kyverno test` on the policies, and the golden-path chart run through every policy
- the tenant files against their JSON schema, with unique app names, and the network rules between applications
- `gitleaks` for secrets, with an extra rule that blocks AWS account IDs
- `actionlint` and `zizmor` on the workflow files

All GitHub Actions are pinned to a full commit SHA. Repository settings are listed in [docs/repo-settings.md](docs/repo-settings.md).

## License

MIT
