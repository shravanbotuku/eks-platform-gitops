# Tenancy, policies and monitoring

How a team's application gets onto the platform, which guardrails it gets, and what checks it on the way in.
Both demo applications run on it. What has been checked is under [Verification](#verification).

## Applications and services

An **application** is a namespace owned by one team. It is made of **services**, each its own Deployment in the
application's namespace. A service's code lives in its own repository (`<app>-<service>`); the values it is
deployed with live in the application's **deploy repository** (`<app>-deploy`), one folder per service.
The demo has two applications, both synthetic:

| Application | Team | Exposure | Services (the edge service is the one with an ingress) |
|---|---|---|---|
| `loan-portal` | `team-lending` | external (internet-facing) | `web` (edge), `applications-api`, `status-api` |
| `loan-review` | `team-operations` | internal (VPN only) | `api` (edge), `decision-engine`, `audit` |

Services of one application call each other over HTTP inside the namespace (`http://<service>:80`).
Between applications everything is denied except the calls listed in the tenant files (next section).

## Onboarding an application

One pull request to this repo, one file for the whole application:

```yaml
# tenants/team-lending/loan-portal.yaml
team: team-lending
app: loan-portal         # also the namespace name
exposure: external       # external | internal | private
size: medium             # small | medium | large
costCenter: lending
deployRepo: https://github.com/shravanbotuku/loan-portal-deploy.git
environments:
  dev: true              # add qa: true, prod: true to promote
services:
  web:
    path: web            # the service's folder in the deploy repository
    edge: true           # the only service with an ingress
  applications-api:
    path: applications-api
  status-api:
    path: status-api
```

CI checks the file against [tenants/schema.json](../tenants/schema.json). It also checks that the file sits
at `tenants/<team>/<app>.yaml`, that no other file uses the same app name, and that an external or internal
application has exactly one edge service (a private one has none). When the pull request is merged, the
`tenants` ApplicationSet renders [charts/tenant](../charts/tenant) for the file. The tenant file is itself
the chart's values file. The chart creates:

1. the guardrails below, owned by the platform;
2. an ArgoCD project `<team>-<app>` for the application;
3. one ArgoCD Application per service, `<app>-<service>`. Each deploys [charts/app](../charts/app) with
   the values in the service's folder of the deploy repository, `<path>/values-<env>.yaml` on `main`. From then on
   the service deploys by merging there (dev, qa and prod each have their own file); this repo is not involved
   again.

Each environment's root chart only picks files that list it under `environments` (the ApplicationSet
post-selector, on the flattened key `environments.<env>`). Adding a service later is a few lines in the same
file; removing one deletes its workloads (its Application has the cascade finalizer).

## What every application gets (charts/tenant)

| Object | What it does |
|---|---|
| Namespace | Labels `team`, `app`, `environment`, `exposure`, `cost-center`; Pod Security `restricted`. ArgoCD never deletes it (`Delete=false`): removing a tenant is a deliberate manual step. |
| ResourceQuota | Total CPU and memory requests, memory limits, pods and volume claims by size, shared by all the application's services. No load balancer or node port Services. |
| LimitRange | Defaults for containers that set nothing; the largest container allowed. |
| NetworkPolicies | Deny all, then allow: same namespace, DNS to CoreDNS, HTTPS out to public addresses only, Prometheus in, and (unless private) the load balancer to the edge service's `http` port only. The other services are reachable from inside the namespace only. |
| RoleBinding | The team's group gets `view` in its namespace. Changes go through Git. |
| AppProject `<team>-<app>` | The services' Applications may deploy only from this repo and the application's deploy repo, only into the application's namespace, and only the kinds the app chart creates. Everything else is refused: cluster objects, the guardrails (quota, limits, network rules, roles), and an ExternalSecret that would read a platform secret. Created in wave -1, before the Applications that use it. |

**Sizes.** `medium` fits three services of two to four pods each at the app chart's defaults (100m CPU,
128Mi memory requested, 256Mi limit per pod), with one extra pod per service during a rolling update:
15 pods use 1.5 of 2 CPU, 1920Mi of 4Gi requested and 3840Mi of 8Gi of limits (computed from the
defaults, not measured). A service that asks for more than the defaults shrinks that room; the quota
rejects pods that do not fit.

The network rules need the VPC CNI's network policy agent, which the infra repo switches on. A service marked `database: true` may also reach its application's database: see [database.md](database.md).

## Calls between applications

Services of one application talk freely inside their namespace. Between applications everything is denied,
except the calls declared in the tenant files, written on both sides so a reviewer sees them in the pull
request:

```yaml
# tenants/team-operations/loan-review.yaml, the called service
  api:
    allowFrom:
      - app: loan-portal
        services: [applications-api, status-api]

# tenants/team-lending/loan-portal.yaml, each calling service
  applications-api:
    callsTo:
      - {app: loan-review, service: api}
```

For each call, `charts/tenant` renders one ingress NetworkPolicy in the called namespace and one egress
NetworkPolicy in the calling namespace. Each names one calling service, one called service and the `http`
port only. `web` is not listed, so its own namespace's egress rules stop it from calling `loan-review`.
HTTPS out leaves out private addresses, so `web` cannot go around this through the internal load balancer.

`loan-review` `api` is also the edge service, so its `http` port is open to the load balancer as well. The infra
repo passes the ranges of the load balancers' subnets (`loadBalancerCidrs`), and the edge rule lets only those in.
No pods run in those subnets: the internal load balancer has its own, the external one uses the public subnets.
If the ranges were empty, the port would accept any source and only the caller's egress rules would block a call;
the infra repo stops its plan when it finds no such subnets.

[scripts/test-network-rules.sh](../scripts/test-network-rules.sh) runs in CI. It renders every tenant
bundle, reads the selectors and ports of the rules, and checks that each call has both halves and that the
allowed calls are exactly the two expected ones. It reads manifests; it does not send traffic. It
also proves it can fail: it adds `web` to the allow list in a copy, and drops one calling half in another,
and expects the test to catch both.

This is network-level control only. The services do not yet authenticate each other (a service mesh or
signed tokens would add that). Paths under `/internal` are for these calls: the load balancer itself answers
`/internal` and `/metrics` with a 404. This is a first layer, not a guarantee: the load balancer compares paths
with upper and lower case, and a framework that does not (ASP.NET Core) would still serve `/Internal/...`. The
service must also refuse `/internal` requests that came through the load balancer.

## The golden-path chart (charts/app)

One service's Deployment, Service, ServiceAccount (named after the service), HorizontalPodAutoscaler,
PodDisruptionBudget, a ServiceMonitor, and, for the edge service only, an Ingress at
`https://<application>.<zone>` on the class that matches the namespace's exposure. The platform sets the
service's name, application, team, exposure and edge flag after the service's own values file, so a service
cannot change them. The defaults already meet every policy:
non-root user, read-only filesystem with a `/tmp` volume, no privilege escalation, all capabilities dropped,
seccomp on, requests and a memory limit, liveness (`/healthz`) and readiness (`/readyz`) probes, two or
more pods spread over zones, a 20-second wait before a pod stops so the load balancer can move traffic away, no
Kubernetes API token. CI renders the chart and runs it through the
policies, so the chart and the policies cannot drift apart unnoticed.

**Wrong values fail.** The chart's schema refuses unknown keys, so a misspelled setting stops the render and
shows as an error in ArgoCD, instead of silently using the default.
[scripts/test-chart-values.sh](../scripts/test-chart-values.sh) proves it in CI.

**Images.** A deploy file names the image without a registry host: `repository: loan-portal-web`. The platform puts
the registry in front, because its address contains the AWS account ID and the deploy repositories are public.
While the platform sets a registry, a name that brings its own host fails the render.

**Secrets.** `env` holds plain settings only; the deploy repositories are public. A secret setting goes in
`secretEnv`, which is empty by default and names a Kubernetes Secret in the application's namespace:

```yaml
secretEnv:
  - name: DATABASE_PASSWORD # the variable the service reads
    secret: api-database    # the Secret's name
    key: password           # the entry inside it
```

The Secret comes from AWS Secrets Manager through an ExternalSecret that the platform adds; a service cannot
create one from its deploy repository. None exists yet: the services sign in to the database without a password
([database.md](database.md)). A pod waits while its Secret is missing, and needs a restart to pick up a changed value.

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

Not yet: image signature checks (`ImageValidatingPolicy`) wait until the service pipelines sign their images.

## Monitoring

kube-prometheus-stack 96.9.1 in `monitoring`: Prometheus (3 days of metrics on a 10 GiB gp3 volume),
Alertmanager (no receivers yet), Grafana, kube-state-metrics, node-exporter.

- Prometheus picks up ServiceMonitors and rules from every namespace, so apps bring their own.
- EKS runs the control plane, so the scheduler, controller manager, etcd and kube-proxy targets are turned
  off, with their alerts.
- Everything runs on Karpenter's nodes except node-exporter, which runs on every node.
- Grafana is at `https://grafana.<zone>` over the VPN, on its own load balancer in dev. Its admin login comes
  from Secrets Manager (`platform/<env>/grafana/admin`, keys `admin-user` and `admin-password`) through
  External Secrets.
- Grafana has no disk: dashboards and data sources come from the chart.

## Known risks

- Kyverno's webhook is on the path of every tenant request. With one replica, a restart briefly blocks
  tenant changes (platform namespaces: see the checklist).
- A service whose folder in the deploy repository has no `values-<env>.yaml` yet fails to render its chart (the image is
  required) and stays out of sync until the file exists. Visible on purpose.
- The tenant file is passed to the chart as a values file by a relative path (`../../tenants/...`). ArgoCD
  allows paths inside the repository; this is on the rebuild checklist.
- Removing a tenant file does not stop the application, on purpose: a mistaken delete in Git must not take it
  down. The service Applications, the AppProject and the namespace stay and keep running. To remove a tenant for
  real, merge the removal, then delete by hand: its service Applications in `argocd` (this removes the workloads),
  then the AppProject `<team>-<app>`, then the namespace.
- Tenant pods cannot reach private addresses over HTTPS. If interface VPC endpoints are on (the infra repo's prod
  settings), AWS APIs behind them resolve to private addresses and are blocked too. No service calls an AWS API over
  HTTPS today: the database sign-in uses the Pod Identity agent on the node, which has its own rule.
- Prometheus and Grafana sizes are starting values, not measurements.

## Verification

The platform has been running in `dev` since 23 December 2026. Timings and problems are in the
[rebuild log](https://github.com/shravanbotuku/eks-platform-infra/blob/main/docs/runbooks/rebuild-log.md). A box is ticked only when that exact check has a recorded result:

- [x] ([output](https://github.com/shravanbotuku/eks-platform-infra/blob/main/docs/runbooks/evidence/2026-12-23/network/policy-refusals.txt)) Kyverno and the policies sync to Healthy; `kubectl get validatingpolicies` lists seven policies
- [ ] A pod with `:latest` in `loan-portal` is rejected with the policy's message; the same pod in `default`
      is not
- [ ] An Ingress with `alb-external` in an internal namespace is rejected
- [ ] `loan-portal` namespace has its labels, quota, limits, network rules and AppProject
- [ ] The six services sync from their repositories; `loan-portal` answers on its address, `loan-review` over the VPN
- [ ] Only the edge service of each application has an Ingress
- [ ] A pod in another namespace cannot reach `loan-portal` pods, and the load balancer reaches only `web`
- [ ] `applications-api` and `status-api` reach `loan-review` `api` on port 80; `web` cannot; `/internal/...`, `/Internal/...` and `/metrics` through the staff address return 404
- [ ] Service port 80 to container port 8080 works across namespaces: AWS documents that the two must be equal for
      network policies, while the controller's source resolves the difference. If it fails, make both 8080
- [ ] A `loan-portal` pod cannot reach `https://loan-review.<zone>` through the internal load balancer
- [ ] The edge rules list the load balancer subnet ranges, and a pod in `default` cannot reach
      `loan-review` `api` (`monitoring` can, to collect metrics)
- [ ] Named ports (`http`) work in the NetworkPolicies with the VPC CNI agent; if not, switch the rules to the numeric port
- [ ] Prometheus targets are up; no always-down control-plane targets
- [ ] Grafana login works with the Secrets Manager password, over the VPN
- [ ] With Kyverno scaled to zero, platform namespaces still accept changes (webhook scope)
