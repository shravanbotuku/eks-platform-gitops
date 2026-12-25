# eks-platform-gitops

Built and tested in `dev` on 23 and 24 December 2026, with all 18 ArgoCD applications synced and healthy. It is now shut down
to save cost, and is rebuilt from code when needed. The pictures, the test results and what broke are in
[`eks-platform-infra`](https://github.com/shravanbotuku/eks-platform-infra), the place to start.

Platform services, policies and tenancy for a multi-team EKS platform, deployed by ArgoCD. It is the second
layer of the project:

| Repo | Layer |
|---|---|
| [`eks-platform-infra`](https://github.com/shravanbotuku/eks-platform-infra) | Cloud and cluster: network, DNS, EKS, identity, database, image registry, ArgoCD install |
| `eks-platform-gitops` (this repo) | Platform services, policies, tenancy, ArgoCD ApplicationSets |
| `loan-portal-web`, `loan-portal-applications-api`, `loan-portal-status-api` | The services of the `loan-portal` demo application, each with its image pipeline |
| `loan-review-api`, `loan-review-decision-engine`, `loan-review-audit` | The services of the `loan-review` demo application, each with its image pipeline |
| `loan-portal-deploy`, `loan-review-deploy` | What each service is deployed with, per environment |

ArgoCD, installed by the infra repo, watches this repo and keeps the cluster in line with it. How that works
is in [docs/platform.md](docs/platform.md), and
[this picture](https://github.com/shravanbotuku/eks-platform-infra/blob/main/docs/images/admission.png)
shows the four gates a change passes. The repo holds no account, cluster or network identifiers: the infra repo
passes those in as Helm values to the root chart.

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
docs/                 how things work (platform, ingress, DNS and secrets, tenancy and policies, databases)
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
