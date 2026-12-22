#!/usr/bin/env bash
# Checks the tenant files (tenants/<team>/<app>.yaml):
# - each file matches tenants/schema.json;
# - it sits in its team's folder and is named after its app;
# - no two files use the same app name (the app name is also the namespace name);
# - an external or internal app has exactly one edge service (the only one with an ingress);
#   a private app has none.
# Needs check-jsonschema on the PATH. Runs in CI; also works locally.
set -euo pipefail

cd "$(dirname "$0")/.."

shopt -s nullglob
files=(tenants/*/*.yaml)
shopt -u nullglob
if [ "${#files[@]}" -eq 0 ]; then
  echo "No tenant files yet; nothing to validate."
  exit 0
fi

check-jsonschema --schemafile tenants/schema.json "${files[@]}"

status=0
for file in "${files[@]}"; do
  team="$(sed -n 's/^team: *//p' "${file}")"
  app="$(sed -n 's/^app: *//p' "${file}")"
  if [ "${file}" != "tenants/${team}/${app}.yaml" ]; then
    echo "::error file=${file}::expected the path tenants/${team}/${app}.yaml"
    status=1
  fi
done

# The services block is indented, so "edge: true" lines count the edge services.
for file in "${files[@]}"; do
  exposure="$(sed -n 's/^exposure: *//p' "${file}")"
  edges="$(grep -cE '^    edge: true\b' "${file}" || true)"
  if [ "${exposure}" = "private" ] && [ "${edges}" -ne 0 ]; then
    echo "::error file=${file}::a private app has no ingress, so it cannot have an edge service"
    status=1
  elif [ "${exposure}" != "private" ] && [ "${edges}" -ne 1 ]; then
    echo "::error file=${file}::${exposure} app needs exactly one edge service, found ${edges}"
    status=1
  fi
done

duplicates="$(sed -n 's/^app: *//p' "${files[@]}" | sort | uniq -d)"
if [ -n "${duplicates}" ]; then
  echo "::error::app names used more than once: ${duplicates}"
  status=1
fi

[ "${status}" -eq 0 ] && echo "${#files[@]} tenant file(s) OK"
exit "${status}"
