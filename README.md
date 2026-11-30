# opendatamaps

A `make` pipeline that turns a city's open data portal into self-hosted vector basemaps: one PMTiles file for the
web (MapLibre, OpenLayers, Leaflet with a plugin) and one MBTiles file for desktop GIS (QGIS, ArcGIS Pro) per
tileset. It is built for **Toronto** from [City of Toronto Open Data](https://open.toronto.ca/) and written so the
same steps can be repeated for other municipalities. **[skills.md](skills.md)** is the step-by-step guide for that.

You can see the Toronto tilesets in use at [williambdavis.ca/projects/torontodata](https://williambdavis.ca/projects/torontodata/).

## Quick start

### 1. Install the tools

| Tool | Used for | macOS (Homebrew) |
|---|---|---|
| GNU make, curl, unzip | the pipeline | preinstalled |
| [jq](https://jqlang.github.io/jq/) | reading the portal's API | `brew install jq` |
| [GDAL](https://gdal.org/) (`ogr2ogr`, `gdalwarp`…) | format and projection conversion | `brew install gdal` |
| [Node](https://nodejs.org/) (version in `.nvmrc`) | the scripts in `scripts/` | `nvm install` |
| [mapshaper](https://github.com/mbloch/mapshaper) | cleaning, clipping, simplifying | `npm install -g mapshaper` |
| [tippecanoe](https://github.com/felt/tippecanoe) ≥ 2.x (with `tile-join`) | tiling | `brew install tippecanoe` |
| Python 3.7+ | `make ortho` only (installs rio-pmtiles into `.venv/`) | preinstalled |

Then check them:

```bash
nvm use          # the Node version in .nvmrc
make deps        # reports anything missing
```

### 2. Build

```bash
make check       # confirm every dataset still exists on the portal (run this first)
make             # download -> clean -> tile -> data/{base,base-light,property-bounds,trees}.{pmtiles,mbtiles}
```

The first run downloads about 1.7 GB into `tmp/raw/`; the slowest steps are the address points, property boundaries
and tree canopy. Intermediate files in `tmp/` grow to several GB (about 9 GB with `make ortho`). Downloads are
kept, so later runs only redo what changed.

### 3. Use the tiles

- **Web:** host the `.pmtiles` files anywhere that answers HTTP range requests and sends CORS headers (S3,
  Cloudflare R2, most static hosts; not GitHub Pages for large files). In MapLibre, register the
  [pmtiles](https://github.com/protomaps/PMTiles) protocol and point a vector source at
  `pmtiles://https://your-host/base.pmtiles`. To see a tileset's layers and attributes, run
  `pmtiles show --metadata data/base.pmtiles`. Ready-made MapLibre styles for each tileset are in
  **[styles/](styles/)**.
- **Desktop GIS:** open the `.mbtiles` files directly in QGIS (Add Layer → Vector Tile Layer), or use `vector.gpkg`
  (`make gpkg`) for the cleaned features themselves.

## Make targets

```
make             same as make all
make all         the four main tilesets, as .pmtiles and .mbtiles
make ortho       optional: aerial imagery as raster tiles (slow: about 2 hours, mostly downloading)
make world       optional: the base layers warped to span the world, for a globe view
make gpkg        optional: the cleaned layers as one GeoPackage (slow, ~900 MB)
make check       confirm every dataset slug resolves on the portal
make fields      print the attribute names of each downloaded file (use when adapting the cleaning rules)
make deps        check the tools are installed
make clean       remove processed files and tilesets, keep downloads
make refresh     clean, delete downloads, and rebuild from scratch
```

Settings are variables at the top of the `Makefile` (dataset slugs, regexes, zooms, tree spacing…), and can be
overridden per run, e.g. `make CANOPY_SPACING=8` or `make MAPSHAPER=mapshaper-xl`.

## Making this for another city

The pipeline only assumes the portal has a CKAN catalogue API, which most municipal portals do. In short:

1. Set `CKAN_API` in the `Makefile` to the new portal's `https://<portal>/api/3/action`.
2. Find each dataset with `scripts/ckan_search.sh "street centreline"` and put its slug in the `SLUG_*` variables.
   Run `make check` until every slug resolves.
3. Run `make download`, then `make fields`, and rewrite the attribute names in the cleaning rules (the `-each` and
   `-filter` expressions) for the new city's schema.
4. Replace the Toronto specifics: `WATER_BBOX`, `OPEN_WATER_REGEX`, `resources/lake_clip.geojson`, the transit
   routes, `resources/label_positions.json`, and the attribution text.
5. Run `make` and check every layer at a few zooms.

**[skills.md](skills.md)** walks through each step in detail: how to map datasets to layers, what to do when the
portal is ArcGIS Hub or Socrata instead of CKAN, which tippecanoe flags to use per layer, the orthoimagery
recipe, and the problems hit in Toronto. It is also written as a [Claude skill](https://docs.claude.com/en/docs/agents-and-tools/agent-skills/overview),
so an AI coding assistant can follow it to adapt the pipeline for you.

## Working on this repo

Tilesets, downloads and intermediates never belong in git: `data/` and `tmp/` are ignored, and a pre-commit hook
refuses any file over 2 MB. Turn the hook on once per clone:

```bash
git config core.hooksPath .githooks
```

## Licence

The code and documentation are under the [MIT licence](LICENSE). The data is not: all map data comes from [City of Toronto Open Data](https://open.toronto.ca/) and is used under the
[Open Government Licence – Toronto](https://open.toronto.ca/open-data-licence/). The tilesets you build are derived
from that data and carry the same attribution. This project is not affiliated with or endorsed by the City of
Toronto. When adapting it for another city, that city's data licence applies; put its name and link in the tileset
attribution.
