# opendatamaps

A `make` pipeline that turns a city's open data portal into self-hosted vector basemaps: one PMTiles file for the
web (MapLibre, OpenLayers, Leaflet with a plugin) and one MBTiles file for desktop GIS (QGIS, ArcGIS Pro) per
tileset. It is built for **Toronto** from [City of Toronto Open Data](https://open.toronto.ca/) and written so the
same steps can be repeated for other municipalities. **[skills.md](skills.md)** is the step-by-step guide for that.

You can see the Toronto tilesets in use at [williambdavis.ca/projects/torontodata](https://williambdavis.ca/projects/torontodata/).

## What it builds

| File (`data/`) | Size | Contents | Zooms |
|---|---|---|---|
| `base.pmtiles` / `.mbtiles` | ~85 MB | The full basemap: roads, buildings, parks, water, rail, transit, neighbourhoods, addresses | 8–16 |
| `base-light.pmtiles` / `.mbtiles` | ~15 MB | A lighter base: no addresses or road polygons, features only from the zoom they are legible at | 8–14 |
| `property-bounds.pmtiles` / `.mbtiles` | ~35 MB | Property boundaries, with feature ids (for hover), as an overlay | 14–16 |
| `trees.pmtiles` / `.mbtiles` | ~130 MB | Hypothetical tree points scattered inside the city's tree canopy polygons, as an overlay | 13–16 |
| `ortho.pmtiles` / `.mbtiles` | ~300 MB | Optional (`make ortho`): current-year aerial imagery as WebP raster tiles, masked to the city | 9–16 |
| `world.pmtiles` / `.mbtiles` + `world.json` | ~95 MB | Optional (`make world`): the base layers stretched so the city spans the globe | 0–7 |
| `vector.gpkg` | ~900 MB | Optional (`make gpkg`): the cleaned layers as a GeoPackage, not tiles | – |

Every tileset carries the data licence in its attribution metadata. Nothing in `data/` or `tmp/` is committed: run
`make` to build it.

## Quick start

### 1. Install the tools

| Tool | Used for | macOS (Homebrew) | Debian / Ubuntu |
|---|---|---|---|
| GNU make, curl, unzip | the pipeline | preinstalled | `apt install make curl unzip` |
| [jq](https://jqlang.github.io/jq/) | reading the portal's API | `brew install jq` | `apt install jq` |
| [GDAL](https://gdal.org/) (`ogr2ogr`, `gdalwarp`…) | format and projection conversion | `brew install gdal` | `apt install gdal-bin` |
| [Node](https://nodejs.org/) (version in `.nvmrc`) | the scripts in `scripts/` | `nvm install` | `nvm install` |
| [mapshaper](https://github.com/mbloch/mapshaper) | cleaning, clipping, simplifying | `npm install -g mapshaper` | `npm install -g mapshaper` |
| [tippecanoe](https://github.com/felt/tippecanoe) ≥ 2.x (with `tile-join`) | tiling | `brew install tippecanoe` | build from source (see its README) |
| Python 3.7+ | `make ortho` only (installs rio-pmtiles into `.venv/`) | preinstalled | `apt install python3-venv` |

Then check them:

```bash
nvm use          # the Node version in .nvmrc
make deps        # reports anything missing
```

macOS ships GNU make 3.81 and bash 3.2; the Makefile and scripts are written for those, so nothing newer is needed.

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
  `pmtiles://https://your-host/base.pmtiles`. Layer names and attributes are listed under [Layers](#layers).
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

## Layout

```
Makefile                   the whole pipeline; settings at the top
.nvmrc                     the Node version
scripts/ckan_download.sh   find + download a resource through the CKAN API
scripts/ckan_check.sh      verify slugs (make check)
scripts/ckan_search.sh     find a slug by text: scripts/ckan_search.sh "tree canopy"
scripts/gtfs_transit.mjs   transit agency GTFS -> transit lines + stations
scripts/canopy_trees.mjs   canopy polygons -> spaced random tree points
scripts/label_rank.mjs     per-label min zoom, decided once at build time so labels don't jump
scripts/add_landmarks.mjs  add resources/landmarks/*.geojson to the buildings, removing those they overlap
scripts/light_prep.mjs     base-light: per-feature min zoom by size (polygons) and road class (centreline)
scripts/world_warp.mjs     rotate + scale layers so the city spans the world (make world)
resources/lake_clip.geojson     rough Lake Ontario extent (the open data has no usable lake polygon)
resources/label_positions.json  hand-placed positions for awkward area labels
resources/landmarks/            hand-modelled landmark buildings (CN Tower & SkyDome)
resources/ortho_wms.xml         the City's orthoimagery tile cache described to GDAL (make ortho)
tmp/raw/                   downloads (git-ignored; never re-fetched unless deleted)
tmp/geojson/               cleaned GeoJSON, one file per layer
tmp/tiles/                 one .mbtiles per layer, before joining
data/                      the finished tilesets (git-ignored)
```

## Layers

Vector tile layer names and their attributes. Styles should only need these.

| Layer | Source dataset | Attributes |
|---|---|---|
| `centreline` | Toronto Centreline (TCL) | `label`, `kind` |
| `roads` | Topographic Mapping - Edge of Road | `kind` |
| `railway` | Toronto Centreline railway classes, minus subway/LRT segments | `kind` (`major`) |
| `parcels` (property-bounds tileset) | Property Boundaries, with generated feature ids, z14+ | `kind` |
| `addresses` | Address Points (Municipal), z16 only (labels from z17) | `num`, `street` |
| `massing` | 3D Massing (WGS84 shapefile), with the buildings under `resources/landmarks/` replaced by those landmarks (stacked slices) | `height`, `base` (m) |
| `parks` | Green Spaces, clipped to the neighbourhood polygons | `kind` |
| `paths` | Centreline trails and walkways (`PATH_REGEX`) inside parks, minus stretches over road polygons; z13+ | `kind`, `label` |
| `admin` | Neighbourhoods (polygons) | `label` |
| `admin_outline` | Neighbourhoods dissolved, minus open water (`OPEN_WATER_REGEX`), as lines: the outline of the city's land, including the Islands | `kind` (`city`) |
| `admin_labels` | z10–11: the six former municipalities; z12+: neighbourhoods, fixed minzoom per label, largest first, ≥ 150 px apart (`scripts/label_rank.mjs`) | `label`, `kind` (`municipality` / `neighbourhood`) |
| `water` | Open lake only: Lake Ontario (clip polygon minus city land) + topographic Lake Ontario / Toronto Harbour, clipped to `WATER_BBOX` | `kind` (`lake`) |
| `water_inland` | All other topographic water bodies: rivers, creeks, ponds, reservoirs | `name`, `kind` (`river` / `pond`) |
| `transit_line` | TTC GTFS (`ttc-routes-and-schedules`): Lines 1, 2, 4, 5, 6 | `ref`, `name` |
| `transit_stop` | TTC GTFS: stations served by those lines, platforms merged | `name`, `lines` (e.g. `1,2`) |
| `canopy` (trees tileset) | Hypothetical tree points scattered in the 2018 Tree Canopy Study tree class (`forest-and-land-cover`, `gridcode = 1`), z13+, none dropped | `tid`, `dbh` (random 0–100) |

## Things to check on the first run

1. **Dataset slugs.** `make check` lists each one. If one fails, `scripts/ckan_search.sh "tree canopy"` finds the
   real slug; then edit the `SLUG_*` line in the Makefile. Portals rename datasets.
2. **Attribute names.** Cleaning reads fields defensively (e.g. `LINEAR_NAME_FULL`, `AREA_CLASS`, `AVG_HEIGHT`).
   After the first download run `make fields` and adjust the `-each` lines if a layer comes out empty. Tweak
   `NOT_STREET_REGEX` the same way.
3. **3D massing** is published only as a shapefile zip, not GeoJSON; it is unzipped and read by mapshaper directly.
   Change `RES_MASSING` to pick a different massing year.
4. **Lake Ontario** is built by erasing the neighbourhood polygons from `resources/lake_clip.geojson`, so its edges
   are straight lines. The whole water layer is clipped to `WATER_BBOX` (city plus ~1–2 km of lake), because a map
   that opens at the tileset bounds would otherwise open on a mostly empty lake.

## Details

### Canopy trees

`canopy` points are not real trees. They are generated inside the tree class of the City's 2018 Tree Canopy Study
(a land cover classification of satellite imagery and LiDAR, published as polygons) by `scripts/canopy_trees.mjs`:
a jittered grid with a minimum distance between trees, so they look scattered but never clump.

- `CANOPY_SPACING` (default 9 m): at most one tree per spacing × spacing cell, and trees at least 0.7 × spacing
  apart. 9 m gives about 2.8 million trees (8 m: 3.56 million).
- `CANOPY_SEED`: same seed, same trees. Change it for a different random layout.
- After changing either, `rm tmp/geojson/canopy.geojson` and run `make`.

Reading the geodatabase uses `OGR_ORGANIZE_POLYGONS=ONLY_CCW`; without it GDAL spends minutes matching holes to
outer rings in these very large polygons.

### base-light

`data/base-light.*` is a lighter basemap (~15 MB vs ~85 MB) built by `make` alongside `base`. Same cleaned layers
minus `addresses` and `roads` (the road polygons), tiled z8–14 (`LIGHT_MAXZOOM`). Before tiling,
`scripts/light_prep.mjs` gives every feature a minimum zoom:

- polygons (water, inland water, parks) appear from the zoom where they are about `LIGHT_MIN_PX` (3) pixels across;
  those too small even at z14 are dropped
- buildings only from z14, and footprints under ~7 m across are dropped (`--area 2`)
- centreline by road class: expressways z8, major arterials z9, minor arterials z10, collectors z12, local streets
  z13, laneways / trails / other z14 (`ROAD_MINZOOM` in the script)
- park paths from z14

Tippecanoe then simplifies hard at low zooms only (`-S 4 --simplify-only-low-zooms`). Settings: the `LIGHT_*`
variables in the Makefile.

### Landmarks

`resources/landmarks/*.geojson` are hand-modelled buildings added to the `massing` layer: stacked polygon slices with
`base` and `top` heights in metres, so towers, tapers and domes extrude properly in 3D. Every open data building
whose footprint intersects a landmark is removed. Drop another file in the folder and run `make`.

### Orthoimagery (`make ortho`)

`data/ortho.pmtiles` is the City's current-year orthorectified aerial imagery as WebP raster tiles, masked to the
neighbourhood boundaries (transparent outside). Source: *Web Map Services* on open.toronto.ca, the `cot_ortho`
MapServer tile cache (Web Mercator, 256 px tiles).

1. `resources/ortho_wms.xml` describes the tile cache to GDAL (WMS driver) as one raster, read no deeper than the
   cache's level 17 (~1.2 m per pixel), at most 4 parallel requests, with fetched tiles cached in `tmp/ortho/cache`
   (a rebuild re-uses them).
2. `gdal_translate -projwin` copies the city's window (`ORTHO_BBOX`) into a local GeoTIFF.
3. `gdalwarp -cutline` masks it to the neighbourhood polygons (an alpha band: transparent outside the city), and
   `gdaladdo` adds overviews so low zooms read fast.
4. `rio pmtiles` (rio-pmtiles, installed into `.venv/` with `PYTHON`, 3.7+) writes 512 px WebP tiles with alpha
   (`ORTHO_QUALITY` 80; JPEG has no transparency) at zooms `ORTHO_ZOOMS` (9–16). `data/ortho.mbtiles` is the same
   tiles copied out with `pmtiles-convert`.

For sharper imagery raise `<TileLevel>` in the XML and the top of `ORTHO_ZOOMS` together (each level is about 4× the
size, build time and requests to the City's server). Be polite to the source: keep `MaxConnections` low.

### World tileset (`make world`)

`data/world.pmtiles` holds every base layer warped so Toronto spans the Web Mercator world from west to east, for a
globe view. `scripts/world_warp.mjs params` derives a similarity transform in Web Mercator metres from the
neighbourhood polygons: rotate by `WORLD_BEARING` (-16.5°), then scale uniformly (~680×) so the rotated city's width
matches the world's, centred on lon 0, lat 0. Shapes keep their proportions and straight lines stay straight. Each
layer is then warped, clipped to the world, and tiled at z0–`WORLD_MAXZOOM` (7). `data/world.json` records the
transform and its `zoomShift` (~9.4), which a map uses to shift its style's zooms. Trees and property boundaries are
not included.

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
