#!/usr/bin/env bash
# Lints every Helm chart in the repo and checks the rendered manifests, and the plain
# manifests in projects/, against the Kubernetes API schemas. A chart is any directory
# with a Chart.yaml.
# Charts whose values come from outside (the root chart gets them from the infra repo)
# keep made-up test values in ci/*-values.yaml; each file is one render.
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

  shopt -s nullglob
  value_files=("${chart}"/ci/*-values.yaml)
  shopt -u nullglob
  [ "${#value_files[@]}" -gt 0 ] || value_files=("")

  for values in "${value_files[@]}"; do
    args=()
    [ -z "${values}" ] || args=(--values "${values}")
    echo "Values: ${values:-chart defaults}"
    helm lint --strict "${args[@]}" "${chart}"
    # -ignore-missing-schemas: some custom resources have no published schema. The Datree
    # catalog covers Karpenter and ArgoCD; anything still unknown is skipped, not failed.
    helm template validate "${chart}" "${args[@]}" |
      kubeconform -strict -summary -ignore-missing-schemas \
        -kubernetes-version "${K8S_VERSION}" \
        -schema-location default \
        -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
  done
  echo "::endgroup::"
done

# Plain manifests (not charts) get the same schema check.
for dir in projects; do
  [ -d "${dir}" ] || continue
  echo "::group::${dir}"
  kubeconform -strict -summary -kubernetes-version "${K8S_VERSION}" \
    -schema-location default \
    -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
    "${dir}"
  echo "::endgroup::"
done
