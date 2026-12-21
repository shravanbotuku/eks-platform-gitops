# Tenancy, policies and monitoring

How a team's app gets onto the platform, which guardrails it gets, and what checks it on the way in.
Written offline: nothing here has run on a cluster yet (see [Verification](#verification)).

## Onboarding an app

One pull request to this repo, one file:

```yaml
# tenants/team-web/storefront.yaml
team: team-web
app: storefront          # also the namespace name
exposure: external       # external | internal | private
size: small              # small | medium | large
costCenter: web
repo: https://github.com/shravanbotuku/eks-platform-apps.git
environments:
  dev: true              # add qa: true, prod: true to promote
```

CI checks the file against [tenants/schema.json](../tenants/schema.json). It also checks that the file sits at
`tenants/<team>/<app>.yaml` and that no other file uses the same app name. When the pull request is merged:

1. `tenant-namespaces` (an ApplicationSet) renders [charts/tenant](../charts/tenant) for the file and creates
   the guardrails below.
2. `tenant-apps` renders [charts/app](../charts/app) with the team's values from its own repository, at
   `<team>/<app>/deploy/values-<env>.yaml` on `main`. From then on the team deploys by merging there; this
   repo is not involved again.

Each environment's root chart only picks files that list it under `environments` (the ApplicationSet
post-selector, on the flattened key `environments.<env>`).

## What every app gets (charts/tenant)

| Object | What it does |
|---|---|
| Namespace | Labels `team`, `app`, `environment`, `exposure`, `cost-center`; Pod Security `restricted`. ArgoCD never deletes it (`Delete=false`): removing a tenant is a deliberate manual step. |
| ResourceQuota | Total CPU and memory requests, memory limits, pods and volume claims by size. No load balancer or node port Services. |
| LimitRange | Defaults for containers that set nothing; the largest container allowed. |
| NetworkPolicies | Deny all, then allow: same namespace, DNS to CoreDNS, HTTPS out, Prometheus in, and (unless private) the load balancer to the serving pods on their `http` port. |
| RoleBinding | The team's group gets `view` in its namespace. Changes go through Git. |
| AppProject `<team>-<app>` | The app's Application may deploy only from this repo and the team's repo, only into its namespace, no cluster objects, and none of the guardrails (quota, limits, network rules, roles). |

The network rules need the VPC CNI's network policy agent. That is an infra-repo setting (see the hand-over
note).

## The golden-path chart (charts/app)

Deployment, Service, ServiceAccount, HorizontalPodAutoscaler, PodDisruptionBudget, an Ingress on the class
that matches the namespace's exposure, and an optional ServiceMonitor. The defaults already meet every policy:
non-root user, read-only filesystem with a `/tmp` volume, no privilege escalation, all capabilities dropped,
seccomp on, requests and a memory limit, readiness and liveness probes, two or more pods spread over zones,
no Kubernetes API token. CI renders the chart and runs it through the policies, so the chart and the policies
cannot drift apart unnoticed.

## Admission policies (Kyverno)

Kyverno 1.20.0. Its chart says that from 1.20 the older `ClusterPolicy` type is no longer enforced, so the
policies use the CEL-based `ValidatingPolicy` type (`policies.kyverno.io/v1`). They apply only to namespaces
with a `team` label (tenant namespaces) and reject the request (`Deny`). A rule on Pods also covers
Deployments and other pod controllers, so the error shows at `kubectl apply` time, not later on a ReplicaSet.

| Policy | Rejects |
|---|---|
| `disallow-latest-tag` | images tagged `latest` or with no tag (digests and fixed tags pass) |
| `require-run-as-non-root` | containers without `runAsNonRoot: true` (pod or container level) |
| `require-requests-limits` | containers without CPU and memory requests and a memory limit |
| `require-read-only-root-fs` | containers without `readOnlyRootFilesystem: true` |
| `disallow-privilege-escalation` | containers without `allowPrivilegeEscalation: false` |
| `restrict-external-ingress` | the `alb-external` ingress class outside namespaces labelled `exposure=external` |
| `restrict-service-types` | Services other than ClusterIP |

Some rules overlap with Pod Security `restricted`. The overlap is on purpose: Kyverno gives clearer messages
and also checks pod controllers, Pod Security is built into Kubernetes and keeps working if Kyverno is down.
The policies never match platform namespaces. Whether a Kyverno outage can still delay requests there (its
webhook settings) is on the rebuild checklist.

The tests in `platform/kyverno-policies/tests` give each policy a passing resource, a failing one and a
platform-namespace resource it must skip. Run them with `scripts/validate-policies.sh` (Kyverno CLI and Helm
on the PATH).

Not yet: image signature checks (`ImageValidatingPolicy`) wait for signed images from the apps repo.

## Monitoring

kube-prometheus-stack 96.9.1 in `monitoring`: Prometheus (3 days of metrics on a 10 GiB gp3 volume),
Alertmanager (no receivers yet), Grafana, kube-state-metrics, node-exporter.

- Prometheus picks up ServiceMonitors and rules from every namespace, so apps bring their own.
- EKS runs the control plane, so the scheduler, controller manager, etcd and kube-proxy targets are turned
  off, with their alerts.
- Everything runs on Karpenter's nodes except node-exporter, which runs on every node.
- Grafana is at `https://grafana.<zone>` on the internal load balancer, like ArgoCD. Its admin login comes
  from Secrets Manager (`platform/<env>/grafana/admin`, keys `admin-user` and `admin-password`) through
  External Secrets.
- Grafana has no disk: dashboards and data sources come from the chart.

## Known risks

- Kyverno's webhook is on the path of every tenant request. With one replica, a restart briefly blocks
  tenant changes (platform namespaces: see the checklist).
- The tenant AppProject is created by the `tenant-namespaces` Application, and the app's Application by
  `tenant-apps`, in the same wave. The app's Application fails until its project exists, then the retry
  policy recovers it. Expected on the first sync of every new tenant.
- The tenant namespace annotation `Prune=false` keeps the namespace when its file is removed. Removing a
  tenant needs `kubectl delete namespace` by hand.
- Prometheus and Grafana sizes are starting values, not measurements.

## Verification

Not run yet. To be recorded at the rebuild, with real output only:

- [ ] Kyverno and the policies sync to Healthy; `kubectl get validatingpolicies` lists seven policies
- [ ] A pod with `:latest` in `storefront` is rejected with the policy's message; the same pod in `default`
      is not
- [ ] An Ingress with `alb-external` in an internal namespace is rejected
- [ ] `storefront` namespace has its labels, quota, limits, network rules and AppProject
- [ ] The demo app syncs from the apps repo and answers on its address
- [ ] A pod in another namespace cannot reach `storefront` pods (network policy)
- [ ] Prometheus targets are up; no always-down control-plane targets
- [ ] Grafana login works with the Secrets Manager password, over the VPN
- [ ] With Kyverno scaled to zero, platform namespaces still accept changes (webhook scope)
