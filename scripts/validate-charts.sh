#!/usr/bin/env bash
# Lints every Helm chart in the repo and checks the rendered manifests against the
# Kubernetes API schemas. A chart is any directory with a Chart.yaml.
# Needs helm and kubeconform on the PATH. Runs in CI; also works locally.
set -euo pipefail

cd "$(dirname "$0")/.."

# The cluster runs this Kubernetes version; kubeconform checks manifests against its schemas.
K8S_VERSION="1.36.0"

mapfile -t charts < <(find . -name Chart.yaml -not -path '*/charts/*' -not -path './.git/*' -exec dirname {} \; | sort)

if [ "${#charts[@]}" -eq 0 ]; then
  echo "No Helm charts yet; nothing to validate."
  exit 0
fi

for chart in "${charts[@]}"; do
  echo "::group::${chart}"
  # Pull in chart dependencies (pinned in Chart.lock) before linting.
  if [ -f "${chart}/Chart.lock" ]; then
    helm dependency build "${chart}"
  fi
  helm lint --strict "${chart}"
  # -ignore-missing-schemas: custom resources (Karpenter, Kyverno, ...) have no built-in schema.
  # The Datree catalog covers many of them; anything still unknown is skipped, not failed.
  helm template validate "${chart}" |
    kubeconform -strict -summary -ignore-missing-schemas \
      -kubernetes-version "${K8S_VERSION}" \
      -schema-location default \
      -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
  echo "::endgroup::"
done
