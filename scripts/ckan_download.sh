#!/usr/bin/env bash
# Download one resource of a Toronto Open Data package.
#
# usage: ckan_download.sh <package-slug> <FORMAT> <out-file> [name-regex]
#
# Looks the package up through the CKAN API, picks the first resource whose
# format matches FORMAT (case-insensitive) and whose name matches name-regex
# (default: 4326, i.e. the WGS84 version), and downloads it.
set -euo pipefail

slug=${1:?package slug required}
fmt=$(tr '[:lower:]' '[:upper:]' <<<"${2:?format required}")
out=${3:?output file required}
pat=${4:-4326}
api=${CKAN_API:-https://ckan0.cf.opendata.inter.prod-toronto.ca/api/3/action}

if ! meta=$(curl -fsS --retry 3 --retry-delay 2 "$api/package_show?id=$slug"); then
  echo "Could not fetch package '$slug'. Closest matches in the catalogue:" >&2
  curl -fsS "$api/package_search?q=${slug//-/+}&rows=5" \
    | jq -r '.result.results[] | "  \(.name)\t\(.title)"' >&2 || true
  exit 1
fi

url=$(jq -r --arg fmt "$fmt" --arg pat "$pat" '
  [.result.resources[] | select(((.format // "") | ascii_upcase) == $fmt)] as $r
  | (($r | map(select((.name // "") | test($pat; "i")))) + $r)
  | map(select(.url != null)) | (.[0].url // empty)' <<<"$meta")

if [[ -z $url ]]; then
  echo "No $fmt resource found for '$slug'. Available resources:" >&2
  jq -r '.result.resources[] | "  \(.format)\t\(.name)"' <<<"$meta" >&2
  exit 1
fi

mkdir -p "$(dirname "$out")"
echo "[$slug] $url"
# HTTP/1.1 + resume: large files over HTTP/2 get reset mid-stream (curl error 92)
curl -fL --http1.1 --retry 5 --retry-delay 5 --retry-all-errors -C - --progress-bar -o "$out.part" "$url"

# Cheap sanity check so an HTML error page never gets cached as data
if [[ $fmt == GEOJSON || $fmt == JSON ]]; then
  head -c 2000 "$out.part" | grep -q '"type"' \
    || { echo "Downloaded file for '$slug' does not look like GeoJSON" >&2; rm -f "$out.part"; exit 1; }
fi

mv "$out.part" "$out"
echo "[$slug] saved $out ($(du -h "$out" | cut -f1))"
