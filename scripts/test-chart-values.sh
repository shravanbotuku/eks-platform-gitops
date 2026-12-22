#!/usr/bin/env bash
# Proves that the app and tenant charts refuse wrong values instead of ignoring them, and that
# secrets, the load balancer ranges and the DNS zone end up in the manifests as intended.
# Needs helm on the PATH. Runs in CI; also works locally.
set -euo pipefail

cd "$(dirname "$0")/.."

failed=0

# $1 chart, $2 the word the error must contain, $3... extra helm arguments
refused() {
  local chart="$1" word="$2" out
  shift 2
  if out="$(helm template test "charts/${chart}" --values "charts/${chart}/ci/test-values.yaml" "$@" 2>&1)"; then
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

tenant="$(helm template test charts/tenant --values charts/tenant/ci/test-values.yaml)"
count "the edge rule names the load balancer ranges" 2 'cidr: 10\.0\.[01]\.0/24' "${tenant}"
tenant="$(helm template test charts/tenant --values charts/tenant/ci/internal-values.yaml)"
count "without ranges the edge rule names none" 0 'cidr: 10\.' "${tenant}"

# The infra repo passes the DNS zone only when there is one. Both cases must keep working.
root="$(helm template test root --values root/ci/test-values.yaml)"
count "with a zone there is an ExternalDNS Application" 1 '^  name: external-dns$' "${root}"
count "with a zone it reaches the platform config and the tenants" 2 '^ +domain: "?lab\.example\.com"?$' "${root}"
root="$(helm template test root --values root/ci/no-domain-values.yaml)"
count "without a zone there is no ExternalDNS Application" 0 '^  name: external-dns$' "${root}"
count "without a zone the domain is empty" 2 '^ +domain: ""$' "${root}"

[ "${failed}" = 0 ] || exit 1
echo "Chart value tests passed"
