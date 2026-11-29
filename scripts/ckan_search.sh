#!/usr/bin/env bash
# Search the Toronto Open Data catalogue for a dataset slug.
# usage: ckan_search.sh "treed area"
set -euo pipefail
api=${CKAN_API:-https://ckan0.cf.opendata.inter.prod-toronto.ca/api/3/action}
q=${1:?search text required}
curl -fsS -G "$api/package_search" --data-urlencode "q=$q" --data-urlencode "rows=10" \
  | jq -r '.result.results[] | "\(.name)\t\(.title)"'
