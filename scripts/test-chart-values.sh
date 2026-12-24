#!/usr/bin/env bash
# Proves that the charts refuse wrong values instead of ignoring them, and that secrets and the
# optional values from the infra repo end up in the manifests as intended, set and empty.
# Needs helm on the PATH. Runs in CI; also works locally.
set -euo pipefail

cd "$(dirname "$0")/.."

failed=0

# $1 chart, $2 the word the error must contain, $3... extra helm arguments
refused() {
  local chart="$1" word="$2" dir="charts/$1" out
  [ "${chart}" != root ] || dir=root
  shift 2
  if out="$(helm template test "${dir}" --values "${dir}/ci/test-values.yaml" "$@" 2>&1)"; then
    echo "FAILED: ${chart} accepted: $*"
    failed=1
  elif ! grep -qF "${word}" <<< "${out}"; then
    echo "FAILED: ${chart} refused $* but for another reason:"
    echo "${out}"
    failed=1
  else
    echo "refused by ${chart}: $*"
  fi
}

# $1 description, $2 expected count, $3 pattern, $4 manifests
count() {
  local found
  found="$(grep -cE "$3" <<< "$4" || true)"
  if [ "${found}" = "$2" ]; then
    echo "ok: $1"
  else
    echo "FAILED: $1 (expected $2, found ${found})"
    failed=1
  fi
}

refused app replcias --set replcias.min=5
refused app maxx --set replicas.maxx=5
refused app memry --set resources.limits.memry=1Gi
refused app livenes --set probes.livenes=/healthz
refused app runAsUser --set runAsUser=0
refused app tag --set image.tag=latest
# A secret goes through secretEnv only, and needs both the Secret's name and the key.
refused app valueFrom --set 'env[0].name=A' --set 'env[0].valueFrom.secretKeyRef.name=x'
refused app key --set 'secretEnv[0].name=A' --set 'secretEnv[0].secret=x'
refused tenant alowFrom --set 'services.web.alowFrom[0].app=x'
refused tenant exposure --set exposure=public
refused tenant external --set 'loadBalancerCidrs.external[0]=0.0.0.0/0'

app="$(helm template test charts/app --values charts/app/ci/internal-values.yaml)"
count "secretEnv becomes one secretKeyRef" 1 'secretKeyRef:' "${app}"
app="$(helm template test charts/app --values charts/app/ci/test-values.yaml)"
count "no secret and no env by default" 0 'secretKeyRef:|^ +env:' "${app}"
count "a pod keeps serving for 20 s before it stops, within its 60 s" 2 '^ +(seconds: 20|terminationGracePeriodSeconds: 60)$' "${app}"

tenant="$(helm template test charts/tenant --values charts/tenant/ci/test-values.yaml)"
count "the edge rule names the load balancer ranges" 2 'cidr: 10\.0\.[01]\.0/24' "${tenant}"
tenant="$(helm template test charts/tenant --values charts/tenant/ci/internal-values.yaml)"
edge="$(sed -n '/^  name: allow-load-balancer$/,/^---/p' <<< "${tenant}")"
count "without ranges the edge rule names none" 0 'cidr:' "${edge}"
count "but it is there" 1 'port: http}' "${edge}"

# The infra repo passes the DNS zone only when there is one. Both cases must keep working.
root="$(helm template test root --values root/ci/test-values.yaml)"
count "with a zone there is an ExternalDNS Application" 1 '^  name: external-dns$' "${root}"
count "with a zone it reaches the platform config and the tenants" 2 '^ +domain: "?lab\.example\.com"?$' "${root}"
root="$(helm template test root --values root/ci/no-domain-values.yaml)"
count "without a zone there is no ExternalDNS Application" 0 '^  name: external-dns$' "${root}"
count "without a zone the domain is empty" 2 '^ +domain: ""$' "${root}"

# Optional values from the infra repo: each one set and empty.
# The fake ARN is built here: a written-out 12-digit account number would trip the gitleaks rule.
arn="arn:aws:wafv2:us-east-1:$(printf '1%.0s' {1..12}):regional/webacl/example/example"
refused root webAclArn --set webAclArn=my-firewall
refused root internalBalancerSecurityGroup --set internalBalancerSecurityGroup=0.0.0.0/0
refused root dashboardsBalancerSecurityGroup --set dashboardsBalancerSecurityGroup=0.0.0.0/0
refused root argocdGithubLogin --set argocdGithubLogin=maybe
refused app "without a registry host" --set imageRegistry=registry.example.com --set image.repository=other.example.com/web

root="$(helm template test root --values root/ci/test-values.yaml --set "webAclArn=${arn}")"
count "the root chart passes the registry to the tenants" 1 '^ +imageRegistry: "registry\.example\.com"$' "${root}"
count "the root chart passes the firewall" 1 "^ +webAclArn: \"${arn}\"$" "${root}"
count "the root chart passes the log bucket" 1 '^ +accessLogsBucket: "platform-ci-alb-logs"$' "${root}"
root="$(helm template test root --values root/ci/test-values.yaml --set internalBalancerSecurityGroup=sg-0abc0abc0abc0abc0)"
count "the root chart passes the security group" 1 '^ +internalBalancerSecurityGroup: "sg-0abc0abc0abc0abc0"$' "${root}"
count "the root chart passes the login switch" 1 '^ +argocdGithubLogin: true$' "${root}"
root="$(helm template test root --values root/ci/no-domain-values.yaml)"
count "without them the root chart passes empty values" 6 '^ +(imageRegistry|webAclArn|accessLogsBucket|internalBalancerSecurityGroup|dashboardsBalancerSecurityGroup): ""$|^ +argocdGithubLogin: false$' "${root}"

root="$(helm template test root --values root/ci/test-values.yaml)"
count "without a dashboards group Grafana shares the internal load balancer" 1 '^ +ingressClassName: alb-internal$' "${root}"
root="$(helm template test root --values root/ci/test-values.yaml --set dashboardsBalancerSecurityGroup=sg-0def0def0def0def0)"
count "with one Grafana has its own load balancer" 1 '^ +ingressClassName: alb-dashboards$' "${root}"
count "and only Grafana gets that group" 1 'ingress\.kubernetes\.io/security-groups: "sg-0def0def0def0def0"$' "${root}"
count "the root chart passes the dashboards group" 1 '^ +dashboardsBalancerSecurityGroup: "sg-0def0def0def0def0"$' "${root}"

tenant="$(helm template test charts/tenant --values charts/tenant/ci/test-values.yaml)"
count "every service gets the registry" 3 '^ +imageRegistry: "registry\.example\.com"$' "${tenant}"
app="$(helm template test charts/app --values charts/app/ci/internal-values.yaml)"
count "the registry goes in front of the image name" 1 'image: "registry\.example\.com/loan-review-decision-engine:1\.2\.0"$' "${app}"
app="$(helm template test charts/app --values charts/app/ci/internal-values.yaml --set imageRegistry=)"
count "without a registry the image name stays as it is" 1 'image: "loan-review-decision-engine:1\.2\.0"$' "${app}"

config="$(helm template test platform/config --values platform/config/ci/test-values.yaml --set "webAclArn=${arn}")"
count "the firewall is on one load balancer class" 1 '^  wafv2AclArn: ' "${config}"
external="$(sed -n '/^kind: IngressClassParams/,/^---/p' <<< "${config}" | sed -n '/^  name: alb-external/,/^---/p')"
count "and that class is the external one" 1 '^  wafv2AclArn: ' "${external}"
count "access logs are on for both classes" 2 'key: access_logs\.s3\.enabled' "${config}"
count "both classes name the bucket" 2 'value: "platform-ci-alb-logs"' "${config}"
count "GitHub login has its secret" 1 '^kind: ExternalSecret' "${config}"
config="$(helm template test platform/config --values platform/config/ci/test-values.yaml --set internalBalancerSecurityGroup=sg-0abc0abc0abc0abc0)"
count "the internal load balancer gets the security group, once" 1 'ingress\.kubernetes\.io/security-groups: "sg-0abc0abc0abc0abc0"$' "${config}"
count "and the controller still opens the way to the pods" 1 'manage-backend-security-group-rules: "true"$' "${config}"
count "without a dashboards group there is no class for it" 0 'alb-dashboards' "${config}"
config="$(helm template test platform/config --values platform/config/ci/test-values.yaml --set dashboardsBalancerSecurityGroup=sg-0def0def0def0def0)"
dashboards="$(sed -n '/^kind: IngressClassParams/,/^---/p' <<< "${config}" | sed -n '/^  name: alb-dashboards/,/^---/p')"
count "the dashboards class is internal" 1 '^  scheme: internal$' "${dashboards}"
count "and only the monitoring namespace may use it" 1 '^      kubernetes\.io/metadata\.name: monitoring$' "${dashboards}"
config="$(helm template test platform/config --values platform/config/ci/test-values.yaml --set accessLogsBucket= --set argocdGithubLogin=false)"
count "without a security group the ingress names none" 0 'security-group' "${config}"
count "without values there is no firewall, log setting or login secret" 0 'wafv2AclArn|access_logs|^kind: ExternalSecret' "${config}"
count "the ArgoCD address does not depend on GitHub login" 1 '^kind: Ingress$' "${config}"
config="$(helm template test platform/config --values platform/config/ci/no-domain-values.yaml --set argocdGithubLogin=true)"
count "GitHub login without a zone creates no secret" 0 '^kind: ExternalSecret' "${config}"

# The application's database, set and empty. The real tenant file, so its "database: true" lines count.
review=tenants/team-operations/loan-review.yaml
databases=(--set region=us-east-1 --set databases.loan-review.host=loan-review.example.com
  --set databases.loan-review.port=5432 --set databases.loan-review.name=loan_review
  --set 'databases.loan-review.cidrs={10.0.4.0/24,10.0.5.0/24}')
refused app "set by the platform" --set database.host=db.example.com --set 'env[0].name=DATABASE_USER' --set 'env[0].value=api'
refused root databases --set databases.loan-review.port=5433
refused root databases --set databases.other.host=db.example.com

tenant="$(helm template test charts/tenant --values "${review}" --set environment=dev "${databases[@]}")"
count "two services get the database's address" 2 '^ +host: "loan-review\.example\.com"$' "${tenant}"
count "the third gets none" 1 '^ +host: ""$' "${tenant}"
rule="$(sed -n '/^  name: allow-database$/,/^---/p' <<< "${tenant}")"
count "only api and audit may reach the database" 1 'values: \["api","audit"\]' "${rule}"
count "at the database's subnets and the Pod Identity agent only" 3 'cidr: ' "${rule}"
count "the Pod Identity agent is one address" 1 'cidr: 169\.254\.170\.23/32' "${rule}"
count "on ports 5432 and 80 only" 2 'port: (5432|80)\}' "${rule}"
tenant="$(helm template test charts/tenant --values "${review}" --set environment=dev --set region=us-east-1)"
count "without a database no service gets an address" 3 '^ +host: ""$' "${tenant}"
count "without a database there is no rule and no certificate" 0 'allow-database|rds-ca|169\.254\.170\.23/32' "${tenant}"
tenant="$(helm template test charts/tenant --values tenants/team-lending/loan-portal.yaml --set environment=dev "${databases[@]}")"
count "another application gets nothing" 0 'loan-review\.example\.com|allow-database|rds-ca' "${tenant}"

app="$(helm template test charts/app --values charts/app/ci/database-values.yaml)"
count "the service gets its six settings" 6 'name: (DATABASE_(HOST|PORT|NAME|USER|CA_FILE)|AWS_REGION),' "${app}"
count "it signs in under its own name" 1 'name: DATABASE_USER, value: "audit"' "${app}"
count "never a password" 0 'DATABASE_PASSWORD' "${app}"
app="$(helm template test charts/app --values charts/app/ci/database-values.yaml --set database.host=)"
count "without a database the service gets no settings" 0 'DATABASE_|AWS_REGION|rds-ca' "${app}"

root="$(helm template test root --values root/ci/test-values.yaml)"
count "with a database there is a setup for it" 1 '^  name: databases$' "${root}"
root="$(helm template test root --values root/ci/no-domain-values.yaml)"
count "without one there is none" 0 '^  name: databases$' "${root}"
setup="$(helm template test platform/database --values "${review}" --set environment=dev --set region=us-east-1 --set 'cidrs={10.0.4.0/24}')"
count "the setup covers the services that use the database" 1 '^  services: "api,audit"$' "${setup}"
count "it reads the login infra writes" 1 'key: platform/dev/loan-review/database/admin$' "${setup}"

# Helm charts cannot share a file, so there are two copies of the RDS certificates.
if diff -rq --exclude=setup.sql charts/tenant/files platform/database/files; then
  echo "ok: both copies of the RDS certificates are the same"
else
  failed=1
fi

[ "${failed}" = 0 ] || exit 1
echo "Chart value tests passed"
