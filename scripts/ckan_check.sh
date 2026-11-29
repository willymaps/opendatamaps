#!/usr/bin/env bash
# Confirm each dataset slug exists on the portal and list its resources.
# usage: ckan_check.sh <slug> [<slug> ...]
set -uo pipefail
api=${CKAN_API:-https://ckan0.cf.opendata.inter.prod-toronto.ca/api/3/action}
status=0
for slug in "$@"; do
  echo "== $slug"
  if meta=$(curl -fsS --retry 2 "$api/package_show?id=$slug"); then
    jq -r '.result.resources[] | select((.format // "") | test("GEOJSON|SHP|JSON"; "i")) | "   \(.format)\t\(.name)"' <<<"$meta"
  else
    echo "   NOT FOUND. Try: scripts/ckan_search.sh \"${slug//-/ }\""
    status=1
  fi
done
exit $status
