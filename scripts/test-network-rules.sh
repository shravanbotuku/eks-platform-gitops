#!/usr/bin/env bash
# Tests the rules for calls between applications (charts/tenant/templates/cross-namespace.yaml).
# Renders the tenant bundle of every tenants/<team>/<app>.yaml, reads the selectors of the
# NetworkPolicies that come out, and checks that:
# 1. every allowed call has both halves: an ingress rule on the called side (allowFrom) and an
#    egress rule on the calling side (callsTo);
# 2. the allowed calls are exactly the ones listed in "expected" below, so a new one is a
#    deliberate change here as well as in the tenant files. loan-portal's customer-facing
#    "web" is not among them;
# 3. HTTPS egress leaves out private addresses, so no pod can go around the rules through the
#    internal load balancer.
# Then it proves the test itself catches mistakes, on copies of the tenant files.
# Reads manifests only: that the cluster enforces them is checked at the rebuild.
# Needs helm on the PATH. Runs in CI; also works locally.
set -euo pipefail

cd "$(dirname "$0")/.."

# <app>/<service>-><app>/<service>:<port>
expected="loan-portal/applications-api->loan-review/api:http
loan-portal/status-api->loan-review/api:http"

render() {
  local file
  for file in "$1"/*/*.yaml; do
    helm template tenant charts/tenant --values "${file}" --set environment=dev
    echo "---"
  done
}

# Reads manifests; prints "in <call>" or "out <call>" for each NetworkPolicy that names another
# namespace. A missing pod or namespace name is printed as ANY, which never matches "expected".
# kube-system (DNS) and monitoring (Prometheus) are the platform's own rules and are skipped.
calls() {
  awk '
    function flush() {
      if (policy && peer && ns != "kube-system" && ns != "monitoring") {
        if (ns == "") ns = "ANY"
        if (self == "") self = "ANY"
        if (other == "") other = "ANY"
        if (port == "") port = "ANY"
        if (ingress) print "in " ns "/" other "->" home "/" self ":" port
        else print "out " home "/" self "->" ns "/" other ":" port
      }
      policy = peer = ingress = 0; home = ns = self = other = port = ""
    }
    /^---/ { flush() }
    /^kind: NetworkPolicy/ { policy = 1 }
    /^  namespace:/ { home = $2 }
    /policyTypes:.*Ingress/ { ingress = 1 }
    /namespaceSelector:/ { peer = 1 }
    /kubernetes.io\/metadata.name:/ { ns = $2 }
    /app.kubernetes.io\/name:/ { if (peer) other = $2; else self = $2 }
    /port:/ { port = $NF; sub(/}$/, "", port) }
    END { flush() }'
}

# Returns 0 when the tenant files in directory $1 pass every check; says why not otherwise.
check() {
  local manifests found ins outs status=0
  manifests="$(render "$1")"
  found="$(calls <<< "${manifests}")"
  ins="$(sed -n 's/^in //p' <<< "${found}" | sort)"
  outs="$(sed -n 's/^out //p' <<< "${found}" | sort)"

  if [ "${ins}" != "${expected}" ]; then
    echo "  incoming rules differ from the expected calls (< expected, > found):"
    diff <(echo "${expected}") <(echo "${ins}") | sed 's/^/    /' || true
    status=1
  fi
  if [ "${outs}" != "${expected}" ]; then
    echo "  outgoing rules differ from the expected calls (< expected, > found):"
    diff <(echo "${expected}") <(echo "${outs}") | sed 's/^/    /' || true
    status=1
  fi
  if [ "$(grep -c 'cidr: 0.0.0.0/0' <<< "${manifests}")" != "$(grep -cE 'except: \[10\.0\.0\.0/8, 172\.16\.0\.0/12, 192\.168\.0\.0/16' <<< "${manifests}")" ]; then
    echo "  a rule allows all addresses without leaving out the private ranges"
    status=1
  fi
  return "${status}"
}

echo "Real tenant files:"
check tenants
echo "  only these calls are allowed, on both sides:"
sed 's/^/    /' <<< "${expected}"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# Changes a copy of one tenant file with a sed expression and expects check to fail.
# $1 description, $2 file, $3 sed expression
must_fail() {
  local copy="${work}/tenants"
  rm -rf "${copy}"
  cp -r tenants "${copy}"
  sed -i "$3" "${copy}/$2"
  if cmp -s "tenants/$2" "${copy}/$2"; then
    echo "FAILED: the control \"$1\" changed nothing; update it to the tenant file's layout"
    exit 1
  fi
  if check "${copy}" > "${work}/out.txt"; then
    echo "FAILED: not caught: $1"
    exit 1
  fi
  echo "Control caught: $1"
}

must_fail "web allowed in on the called side" team-operations/loan-review.yaml \
  's/services: \[applications-api, status-api\]/services: [web, applications-api, status-api]/'
must_fail "status-api loses its calling half" team-lending/loan-portal.yaml \
  '/path: status-api/{n;N;d}'

echo "Network rule tests passed"
