# Ingress, DNS and secrets

How a name like `argocd.lab.shravanbotuku.dev` reaches a pod, and how secrets reach the cluster without
touching Git. Written before anything has run: the checklist at the end is filled in at the rebuild.

## The path of a request

```
laptop on the Client VPN
  -> DNS: argocd.lab.shravanbotuku.dev (record in the Route 53 sub-zone, made by ExternalDNS)
  -> internal Application Load Balancer (made by the AWS Load Balancer Controller, HTTPS, ACM certificate)
  -> argocd-server pod
```

| Piece | Who creates it | Where it is defined |
|---|---|---|
| DNS sub-zone, ACM certificate, IAM roles | Terraform (infra repo) | the infra repo |
| Load balancer | AWS Load Balancer Controller, from an Ingress | `platform/config/templates/argocd-ingress.yaml` |
| DNS record | ExternalDNS, from the same Ingress | nothing: it reads the Ingress |
| Which load balancer an Ingress gets | IngressClass `alb-internal` or `alb-external` | `platform/config/templates/ingressclasses.yaml` |

Terraform creates no load balancer and no DNS record. They exist because an Ingress exists, so they are
removed with it.

**Firewall and access logs.** Two optional values from the infra repo set these for every Ingress at once, on the
ingress classes. `webAclArn` puts the web firewall (AWS WAF) on the external load balancer only. `accessLogsBucket`
turns on access logs for both load balancers. Both values contain the account ID, so they are never written here.
Clearing a value later does not switch the feature off on a load balancer that already exists: the controller
leaves settings alone when they are missing.

**Who reaches the internal load balancer.** The infra repo passes `internalBalancerSecurityGroup`, a security group that
accepts only the Client VPN on port 443. It is set on ArgoCD's ingress alone, because the controller uses it for the
whole shared load balancer. When it is empty, the controller makes an open group instead.

**Who reaches Grafana.** A group on a load balancer opens everything behind it, and internal applications may have no login.
So people who need only the dashboards get no access to the internal one: `dashboardsBalancerSecurityGroup` gives Grafana
its own load balancer, and only the `monitoring` namespace can use it. When it is empty, Grafana shares the internal one.

## DNS: a delegated sub-zone

Each environment publishes its names in its own Route 53 hosted zone, a sub-domain of the personal domain,
delegated once with an NS record at the domain's DNS host. dev uses `lab.shravanbotuku.dev`; the name is
not set in this repo: the infra repo finds the environment's zone and passes it to the root chart as `domains`.
An environment without a zone gets no ExternalDNS and no ArgoCD address.

Why not an API token on the main zone: such a token can edit every record of the domain, including the personal
website, and has to be stored somewhere. With a sub-zone, ExternalDNS gets an IAM role (EKS Pod Identity) that can
edit only that one zone, so nothing is stored and the blast radius is one sub-domain.

ExternalDNS is set to `sync` with an owner id (the cluster name): it creates and deletes only records it marked as
its own, so removing an Ingress removes its record and nothing is left in the zone at teardown.

The zone is public, so the internal load balancer's name resolves to private addresses for anyone who asks. That
exposes an IP, not access. A private hosted zone would hide it; it is not built.

## Ingress classes

| Class | Load balancer | Used for |
|---|---|---|
| `alb-internal` | internal, private subnets, one shared ALB | ArgoCD, internal apps; Grafana where it has no load balancer of its own |
| `alb-dashboards` | internal, private subnets, its own ALB | Grafana, when `dashboardsBalancerSecurityGroup` is set |
| `alb-external` | internet-facing, public subnets, one shared ALB | the public frontend only |

All use TLS 1.2 as the minimum (TLS 1.3 preferred) and drop invalid headers. `alb-external` works only in
namespaces labelled `exposure=external`: the controller ignores the class anywhere else, so an internal service
cannot be published by mistake.

## Secrets

External Secrets reads AWS Secrets Manager and writes ordinary Kubernetes Secrets. The `ClusterSecretStore`
`aws-secrets-manager` holds no credentials; the controller uses its own Pod Identity role, whose IAM policy
limits it to `platform/<environment>/*`. A secret in Git is only ever a pointer (an `ExternalSecret`).

First use: the GitHub OAuth app for the ArgoCD login. Its client ID and secret are one Secrets Manager entry,
`platform/<environment>/argocd/dex-github`, a JSON object with keys `clientID` and `clientSecret`. The
`ExternalSecret` in `platform/config/templates/argocd-dex-secret.yaml` copies it into the Secret
`argocd-dex-github` in the `argocd` namespace, which ArgoCD's Dex reads. Dex itself and the sign-in rules are
set in the ArgoCD install (infra repo): only the owner's GitHub user (matched by its numeric user ID, not by a
GitHub organization or team) is admin, everyone else gets no permissions,
and the local admin account stays as a break-glass login. The `ExternalSecret` is created only when the infra repo
passes `argocdGithubLogin: true` and there is a domain; otherwise it would wait for an entry that does not exist, and an
unhealthy `platform-config` holds back the waves after it.

## What has to exist outside this repo

The infra repo creates:

- Pod Identity roles for `kube-system/aws-load-balancer-controller`, `external-dns/external-dns` and
  `external-secrets/external-secrets`.
- The Route 53 sub-zone and its certificate (`dns` root). Delegating the sub-zone is one NS record added by hand.
- ArgoCD with Dex and its address, when there is a zone and an admin user.

Created by hand, so no value ever enters Git or Terraform state:

| Secrets Manager entry | Keys | Needed when |
|---|---|---|
| `platform/<env>/argocd/dex-github` | `clientID`, `clientSecret` | GitHub sign-in is on |
| `platform/<env>/grafana/admin` | `admin-user`, `admin-password` | Before the first sync: Grafana waits for it, and the tenants wait for Grafana |

## Versions

| Chart | Version | Note |
|---|---|---|
| aws-load-balancer-controller | 3.8.0 | latest at the time of writing |
| external-dns | 1.24.0 (app 0.24.0) | latest |
| external-secrets | 2.15.0 | not 3.0.0: that major release was only days old when this was chosen |

## Known risks, to check at the rebuild

- **Certificates that change on every render.** The load balancer controller and External Secrets both create
  certificates for their webhooks. Both Applications ignore those fields (`ignoreDifferences`) so ArgoCD does not
  report permanent drift. Confirm both show Synced and stay so.
- **Two default storage classes.** EKS ships a default `gp2` class; ours (`gp3`) is also marked default. Kubernetes
  picks the newest default. Confirm a PVC without a class gets `gp3`.
- **ExternalDNS cannot create a record** without its role: it fails with an access error if the infra `cluster` root was applied before the `dns` root. Apply `cluster` again.

## Verification

The platform has been running in `dev` since 23 December 2026. Timings and problems are in the
[rebuild log](https://github.com/shravanbotuku/eks-platform-infra/blob/main/docs/runbooks/rebuild-log.md). A box is ticked only when that exact check has a recorded result:

- [ ] All Applications Healthy and Synced (load balancer controller and External Secrets stay Synced)
- [ ] The internal ALB appears when the ArgoCD Ingress is applied (time from sync to active)
- [ ] ExternalDNS creates `argocd.<zone>`; the name resolves; the page loads over the VPN with a valid certificate
- [ ] HTTP redirects to HTTPS
- [ ] The web firewall is attached to the external load balancer and not to the internal one
- [ ] Access logs of both load balancers arrive in the bucket
- [ ] The `ExternalSecret` becomes `Ready` and the Secret `argocd-dex-github` exists
- [ ] Sign in with GitHub works for the owner's user; another GitHub user can sign in but sees nothing
- [ ] A PVC without a class binds a `gp3` volume
- [ ] Deleting the Ingress removes the ALB and the DNS record
