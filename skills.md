---
name: municipal-open-data-tiles
description: Adapt this opendatamaps pipeline to build self-hosted vector basemap tilesets (PMTiles + MBTiles) for another city from its own open data portal (usually a CKAN catalogue). Use when someone wants Toronto-style basemap tiles for a different municipality: finding the datasets, mapping them to layers, rewriting the cleaning rules for the new schema, tiling with tippecanoe, and optionally adding orthoimagery.
---

# Municipal open data tiles

This guide reproduces the Toronto pipeline in this repository for another city. Toronto's files are the working
reference; every path below is relative to the repository root. The end result for the new city:

- `base`: the full basemap. `base-light`: a lighter base. `property-bounds` and `trees`: optional overlays.
  Each as `data/<name>.pmtiles` (web) and `data/<name>.mbtiles` (desktop GIS).
- Optional: `ortho`, the city's aerial imagery as masked raster tiles; `world`, the city stretched over the globe.

Work in a copy of the repository (or a branch) per city. Keep the Makefile's structure and targets; change the
settings at the top and the cleaning rules.

## 0. Before you start

1. **Find the portal's API.**
   - **CKAN** (most municipal portals, including Toronto): try
     `https://<portal>/api/3/action/package_search?q=roads`. If it answers JSON, set `CKAN_API` in the Makefile to
     `https://<portal>/api/3/action` and the download scripts work unchanged. Some portals put CKAN on a different
     host than the website (Toronto's is `ckan0.cf.opendata.inter.prod-toronto.ca`); the portal's developer or API
     page says which.
   - **ArcGIS Hub / ArcGIS Online:** each dataset is a FeatureServer layer. Download GeoJSON with
     `<layer-url>/query?where=1=1&outFields=*&outSR=4326&f=geojson`, paging with `resultOffset` and
     `resultRecordCount` past the server's max record count. Replace `scripts/ckan_download.sh` with a script that
     does that, and keep its arguments (`<id> <format> <out-file>`) so the Makefile rules don't change.
   - **Socrata** (`data.<city>.gov`): `https://<domain>/resource/<id>.geojson?$limit=50000&$offset=…`, or the
     dataset's export link. Same approach: swap only the download script.
2. **Read the licence.** Note its exact name and URL. It goes into every tileset's `--attribution`, and anyone
   publishing a map from the tiles must show it.
   - Claim no ownership of, and no liability for, the data or the derived tilesets; say the data is provided as
     is, without warranty.
3. **Check the tools:** `nvm use && make deps`. See the README's install table. For imagery only: Python 3.7+.
   - macOS ships GNU make 3.81 and bash 3.2. Don't use newer make or bash features in recipes (no `.ONESHELL`, no
     associative arrays, no `${var,,}`).

## 1. Map the datasets to layers

Find each dataset's identifier (in CKAN, the package `name`, also called its slug) and which resource to use:
format, and preferably WGS84 / EPSG:4326. `scripts/ckan_search.sh "street centreline"` searches the catalogue.

Put the slugs in the `SLUG_*` variables at the top of the Makefile, and resource-name patterns in `RES_*` where a
package has several files (e.g. a year, or `4326` for the WGS84 copy). Run `make check` until every slug resolves.

| Layer | What to look for | Toronto dataset |
|---|---|---|
| `centreline` | Street centrelines with a road-class field and street names | `toronto-centreline-tcl` |
| `roads` | Edge-of-road / pavement polygons (optional, high zoom only) | `topographic-mapping-edge-of-road` |
| `parcels` | Property or parcel boundaries | `property-boundaries` |
| `addresses` | Address points with a house number | `address-points-municipal-…` |
| `massing` | Building footprints, ideally with a height | `3d-massing` |
| `parks` / `paths` | Parks, green spaces; trails (often a class in the centreline) | `green-spaces` |
| `admin` / `admin_labels` / `admin_outline` | Neighbourhoods or wards; the dissolved outline is the city's edge | `neighbourhoods` |
| Second label tier | Former municipalities, boroughs or districts, labelled at low zoom | `former-municipality-boundaries` |
| `water` / `water_inland` | Waterbodies and rivers | `topographic-mapping-waterbodies-and-rivers` |
| `transit_line` / `transit_stop` | The transit agency's GTFS feed (`shapes.txt`, `stops.txt`, `routes.txt`) | `ttc-routes-and-schedules` |
| `canopy` | Tree canopy or land cover polygons, to scatter points inside | `forest-and-land-cover` |
| `railway` | Usually a class within the centreline | (from centreline) |
| `ortho` | Orthoimagery as a tile service (ArcGIS MapServer cache, XYZ, WMTS) | Web Map Services (`cot_ortho`) |

**Rules:**

- Use only the city's own data unless the person agrees to another source. If a layer isn't on the portal, leave it
  out (remove it from `LAYERS` and the tileset definitions) rather than mixing in OpenStreetMap.
- Large lakes or sea are often missing or coarse. Draw a rough clip polygon in `resources/` (see
  `resources/lake_clip.geojson`); the water rules erase land from it, so its edges only need to be in the water.
- A GTFS feed may live on the agency's own site rather than the portal. Download it with `curl` in its own rule.

## 2. Download

`scripts/ckan_download.sh <slug> <FORMAT> <out-file> [name-regex]` calls `package_show`, picks the first resource
matching the format and name pattern (default `4326`), downloads with resume (`curl --http1.1 -C -`), and rejects an
HTML error page saved under a data file's name.

- Files land in `tmp/raw/` and are downloaded once; make's file targets skip them on later runs. `make refresh`
  deletes them.
- If a dataset is only a shapefile or geodatabase zip, download the zip and convert it in the cleaning rule with
  `ogr2ogr -t_srs EPSG:4326` or `mapshaper -i <file.shp> -proj wgs84` (see the massing and canopy rules).
- Very large GeoJSON (address points, parcels) needs room in Node: `NODE_OPTIONS=--max-old-space-size=8192` is set
  in the Makefile.

## 3. Clean: one GeoJSON per layer in `tmp/geojson/`

Run `make download`, then `make fields` to print every raw file's attribute names. The cleaning rules (the
`$(GJ)/<layer>.geojson` targets in the Makefile) are where most of the per-city work is: rewrite their field names,
filters and class mappings for the new schema. Keep only the attributes the styles use; it is the biggest size win.

- **Roads:** normalise the road class to a small set (`kind`: expressway / major / minor / collector / local /
  path …) and drop non-street features with `NOT_STREET_REGEX` (rivers, shorelines, ferry routes, hydro lines…).
  Keep the street name as `label`.
- **Transit:** `scripts/gtfs_transit.mjs <gtfs-dir> lines.geojson stops.geojson <route refs>` draws each route from
  its longest shape and merges platforms into stations by name. Set `TRANSIT_ROUTES` to the rapid-transit
  `route_short_name`s.
- **Admin labels:** `scripts/label_rank.mjs` gives each label a fixed minimum zoom, largest area first and at least
  `ADMIN_LABEL_PX` apart, so labels are chosen once at build time and never jump as the map pans. Add hand-placed
  positions for awkward shapes in `resources/label_positions.json`. If the city has a second tier (boroughs,
  districts), show it up to `MUNICIPALITY_LABEL_MAXZOOM`.
- **City outline (`admin_outline`):** dissolve the admin polygons and cut out open water (`OPEN_WATER_REGEX`), so
  islands get their own shoreline. `OUTLINE_MIN_AREA` drops slivers.
- **Water:** split open water (lake, sea, harbour: `water`) from inland water (`water_inland`) and clip both to
  `WATER_BBOX`, the city plus a little margin, so a map opening at the tileset bounds isn't mostly water.
- **Parks:** clip to land (the admin polygons).
- **Canopy trees:** `scripts/canopy_trees.mjs` scatters points on a jittered grid inside the canopy polygons with a
  fixed seed. Say clearly wherever they are shown that they are hypothetical, not a tree inventory. If the city has
  a real street-tree inventory, use it instead and drop the generator.
- **Landmarks (optional):** hand-modelled buildings in `resources/landmarks/` replace the buildings they overlap
  (`scripts/add_landmarks.mjs`). Delete Toronto's file for another city.

Remove or replace every Toronto-specific value: `WATER_BBOX`, `OPEN_WATER_REGEX`, `PATH_REGEX`,
`CANOPY_GRIDCODE`, `resources/lake_clip.geojson`, `resources/label_positions.json`, `resources/landmarks/`,
`ORTHO_BBOX`, the `--name` and `--attribution` strings, and the header comments.

## 4. Tile and join

The Makefile tiles each layer separately into `tmp/tiles/<layer>.mbtiles` (one tippecanoe run per layer), then
`tile-join` combines layers into each tileset, written as both `.pmtiles` and `.mbtiles`.

**Starting zoom ranges** (keep the style's minzooms in step with these):

| Layer | Zooms and flags |
|---|---|
| water, admin, parks, centreline, transit | z8–16 |
| paths | z13–16 |
| roads, massing | z10–16 (buildings mostly matter from z14) |
| parcels | z14–16, `--generate-ids` (needed for hover feature-state) |
| addresses | z16 only, labelled from z17 |
| canopy points | z13–16 |

**Flags:**

- `-pk -pf` (no tile size or feature limits) for layers that must not thin out: parcels, buildings, addresses,
  trees.
- `-r1` stops point dropping: stations, labels, trees.
- `--drop-smallest-as-needed` / `--coalesce-densest-as-needed` for parks and road polygons.
- Beware that tippecanoe's "as needed" thresholds apply to a whole zoom level: one very dense tile thins every tile
  at that zoom. For dense layers that must look complete at every zoom, build low and high zooms in separate runs
  and `tile-join` them, rather than capping tile size in one run.

**Tilesets:**

- `base`: every layer except the overlays. `property-bounds` and `trees`: separate overlay tilesets, loaded only
  when a map turns them on.
- `base-light`: `scripts/light_prep.mjs` sets each feature's minzoom (polygons by on-screen size, roads by class);
  build z8–14 with `-S 4 --simplify-only-low-zooms`. About a fifth of `base`'s size. Adjust `ROAD_MINZOOM` in the
  script to the new city's road classes.
- Pass `--name` and `--attribution='<a href="LICENCE_URL">LICENCE NAME</a>'` to every `tile-join`.

## 5. Orthoimagery (optional)

Use this when the city publishes aerial imagery as an ArcGIS MapServer tile cache or another XYZ/TMS service.

1. **Describe the service to GDAL** in `resources/ortho_wms.xml`, a GDAL_WMS file with a TMS service. Set
   `ServerUrl` to the cache's `/tile/${z}/${y}/${x}` and `TileLevel` to the deepest level to read (16 ≈ 2.4 m/px,
   17 ≈ 1.2 m/px). Turn on `Cache`, set a descriptive `UserAgent`, and keep `MaxConnections` at 4 or less.
   - The file must start with `<GDAL_WMS>`; put comments inside it.
   - Read the service's terms and keep the request rate low.
2. **Copy the city's window locally:** `gdal_translate -projwin_srs EPSG:4326 -projwin <bbox>` into a tiled GeoTIFF.
3. **Mask it:** `gdalwarp -cutline admin.geojson -dstalpha`, then `gdaladdo` for overviews. Mask the local GeoTIFF,
   never the WMS source directly: that stalls. Toronto's run took about 2 hours, mostly downloading.
4. **Tile it:** `rio pmtiles --format WEBP --rgba --tile-size 512 --zoom-levels 9..16`. WebP keeps the alpha band,
   so outside the city is transparent. 512 px tiles at zoom N hold the detail of level N+1.

## 6. Check it before calling it done

- `make check` resolves every slug, and `make` finishes without warnings about dropped features in layers that
  shouldn't drop any.
- Open each `.mbtiles` in QGIS, or the `.pmtiles` at [pmtiles.io](https://pmtiles.io/), and look at z8, z12, z14
  and z16:
  - every layer has features, and the attributes the styles need;
  - water and parks are clipped to land; the city outline closes around islands;
  - labels are spread out at each zoom, not clumped.
- `pmtiles show data/base.pmtiles` reports the expected zoom range, bounds and attribution.
- Imagery is transparent outside the city boundary.

## 7. Using the tiles

The tiles are style-agnostic: any MapLibre style that uses their layer names and attributes works
(`pmtiles show --metadata data/base.pmtiles` lists them; step 1 maps each layer to its dataset). Toronto's styles and viewer (a SvelteKit + MapLibre app with previews, a map viewer and downloads) are
at [williambdavis.ca/projects/torontodata](https://williambdavis.ca/projects/torontodata/).

- Host `.pmtiles` where HTTP range requests and CORS work (S3, Cloudflare R2, most CDNs).
- Rotate the map (`bearing`) so the main street grid is upright; Toronto uses -16.5°.
- Labels can use the device's system fonts with MapLibre GL JS 5.11+ by leaving out the style's `glyphs` URL.

## Pitfalls seen in Toronto

- **Slugs change.** Look them up with `package_search` and fail with suggestions instead of guessing
  (`make check` does this).
- **Large downloads reset over HTTP/2:** use `curl --http1.1` with resume (`-C -`).
- **Address and canopy layers are by far the largest.** Keep them high-zoom only, or as separate overlays.
- **Huge geodatabase polygons:** set `OGR_ORGANIZE_POLYGONS=ONLY_CCW` when reading them, or GDAL spends minutes
  matching holes to rings.
- **Imagery:** never warp straight from the tile service. Copy it to a local GeoTIFF first, then mask and add
  overviews.
- **Zoom-level thinning:** one dense area (a forest, downtown) can force tippecanoe to drop features across a whole
  zoom level; split the build by zoom instead (see step 4).
