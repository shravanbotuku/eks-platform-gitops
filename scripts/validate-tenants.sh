#!/usr/bin/env bash
# Checks the tenant files (tenants/<team>/<app>.yaml):
# - each file matches tenants/schema.json;
# - it sits in its team's folder and is named after its app;
# - no two files use the same app name (the app name is also the namespace name).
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

duplicates="$(sed -n 's/^app: *//p' "${files[@]}" | sort | uniq -d)"
if [ -n "${duplicates}" ]; then
  echo "::error::app names used more than once: ${duplicates}"
  status=1
fi

[ "${status}" -eq 0 ] && echo "${#files[@]} tenant file(s) OK"
exit "${status}"
