#!/usr/bin/env bash
# Checks the Kyverno policies two ways:
# 1. the CLI test suite (platform/kyverno-policies/tests): each policy passes good
#    resources, rejects bad ones and leaves platform namespaces alone;
# 2. the golden-path app chart (charts/app), rendered for every ci/*-values.yaml,
#    passes every policy, so an app on the chart is never rejected at deploy time;
# 3. so does the database setup Job (platform/database), although it runs outside the tenant
#    namespaces the policies apply to.
# Needs kyverno and helm on the PATH. Runs in CI; also works locally.
set -euo pipefail

cd "$(dirname "$0")/.."
policies=(platform/kyverno-policies/*.yaml)

kyverno test platform/kyverno-policies/tests

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

for values in charts/app/ci/*-values.yaml platform/database/ci/*-values.yaml; do
  echo "Golden path: ${values}"
  # helm template writes no namespace; the policies match tenant namespaces by label,
  # so put the resources in a namespace with tenant labels.
  helm template app "${values%/ci/*}" --values "${values}" |
    sed 's/^metadata:$/metadata:\n  namespace: tenant-app/' > "${work}/app.yaml"
  exposure="$(sed -n 's/^exposure: *//p' "${values}")"
  cat > "${work}/values.yaml" <<VALUES
apiVersion: cli.kyverno.io/v1alpha1
kind: Values
namespaceSelector:
  - name: tenant-app
    labels: {team: team-ci, exposure: ${exposure:-internal}}
VALUES
  kyverno apply "${policies[@]}" --resource "${work}/app.yaml" --values-file "${work}/values.yaml" --table
done
