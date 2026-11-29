# Toronto basemap pipeline: City of Toronto Open Data -> data/{base,base-light,property-bounds,trees}.{pmtiles,mbtiles}
#
#   make all        download what's missing -> clean -> tile -> the three tilesets
#   make gpkg       optional: the cleaned layers as data/vector.gpkg (slow, ~900 MB)
#   make check      confirm all dataset slugs exist on open.toronto.ca
#   make fields     list attribute names of the downloaded files
#   make clean      redo processing next time, keep downloads
#   make refresh    redo everything including downloads
#
# Written for the GNU make 3.81 that ships with macOS (no .ONESHELL / .SHELLFLAGS).

SHELL := /bin/bash
.DELETE_ON_ERROR:
.SUFFIXES:

# ---- Tools (override on the command line, e.g. make MAPSHAPER=mapshaper-xl) ----
# mapshaper must be on PATH under the Node version in .nvmrc (`nvm use`).
MAPSHAPER  ?= mapshaper
TIPPECANOE ?= tippecanoe
TILE_JOIN  ?= tile-join
# Address points and parcels are large GeoJSON files; give Node room to parse them.
export NODE_OPTIONS ?= --max-old-space-size=8192

# ---- The open data portal ----
# CKAN action API used by scripts/ckan_*.sh (download, check, search). For another city, point this at
# its portal (https://<portal>/api/3/action) and replace the slugs below.
export CKAN_API ?= https://ckan0.cf.opendata.inter.prod-toronto.ca/api/3/action

# ---- Dataset slugs on open.toronto.ca (verify with `make check`) ----
SLUG_CENTRELINE    := toronto-centreline-tcl
SLUG_ROADS         := topographic-mapping-edge-of-road
SLUG_PARCELS       := property-boundaries
SLUG_ADDRESSES     := address-points-municipal-toronto-one-address-repository
SLUG_MASSING       := 3d-massing
SLUG_PARKS         := green-spaces
SLUG_NEIGHBOURHOODS:= neighbourhoods
SLUG_WATER         := topographic-mapping-waterbodies-and-rivers
SLUG_TRANSIT       := ttc-routes-and-schedules
SLUG_CANOPY        := forest-and-land-cover
SLUG_MUNICIPALITIES:= former-municipality-boundaries

SLUGS := $(SLUG_CENTRELINE) $(SLUG_ROADS) $(SLUG_PARCELS) \
         $(SLUG_ADDRESSES) $(SLUG_MASSING) $(SLUG_PARKS) $(SLUG_NEIGHBOURHOODS) $(SLUG_WATER) \
         $(SLUG_TRANSIT) $(SLUG_CANOPY) $(SLUG_MUNICIPALITIES)

# Resource name patterns (regex, case-insensitive) used to pick one file per dataset
RES_MASSING        := Shapefile_2025
RES_NEIGHBOURHOODS := ^Neighbourhoods - 4326
RES_TRANSIT        := Data
RES_CANOPY         := Geodatabase

# ---- Cleaning knobs (adjust after `make fields`) ----
# Centreline FEATURE_CODE_DESC values (lower case) that are not streets and are dropped
NOT_STREET_REGEX := river|creek|railway|hydro|shoreline|ferry|geostatistical
# TTC GTFS route_short_name values drawn as rapid transit (subway + LRT lines)
TRANSIT_ROUTES   := 1,2,4,5,6
# 2018 Tree Canopy Study land cover class used as canopy (1 = tree)
CANOPY_GRIDCODE  := 1
# Hypothetical trees scattered in the canopy: grid spacing in metres (trees are >= 0.7 x this
# apart) and random seed. After changing either, run: rm tmp/geojson/canopy.geojson
CANOPY_SPACING   := 9
CANOPY_SEED      := 1
# Admin labels: the six pre-1998 former municipalities up to MUNICIPALITY_LABEL_MAXZOOM, then
# neighbourhoods. Neighbourhood labels are thinned at ADMIN_LABEL_ZOOMS (minimum gap in px
# between labels at each of those zooms); all remaining ones appear one zoom after the last.
MUNICIPALITY_LABEL_MAXZOOM := 11
# Water is clipped to this box (west,south,east,north): the city's extent plus ~1-2 km of lake
WATER_BBOX       := -79.66,43.56,-79.10,43.87
# City outline: water bodies (WATERBODY_NAME) treated as open lake and cut out of the city shape,
# and the area (m2) below which land pieces and gaps are treated as slivers
OPEN_WATER_REGEX := lake ontario|toronto harbour
# Centreline FEATURE_CODE_DESC values used as park paths
PATH_REGEX       := trail|walkway
OUTLINE_MIN_AREA := 2000
ADMIN_LABEL_ZOOMS := 12
ADMIN_LABEL_PX    := 150
# Hand-modelled landmark buildings added to the massing layer (replacing the buildings they overlap)
LANDMARKS        := $(wildcard resources/landmarks/*.geojson)

# ---- Layout ----
DL      := bash scripts/ckan_download.sh
NODE    ?= node
RAW     := tmp/raw
GJ      := tmp/geojson
TILES   := tmp/tiles
UNZIP   := tmp/unzip
GPKG    := data/vector.gpkg

LAYERS := water water_inland parks paths roads parcels massing admin admin_outline \
          admin_labels centreline railway addresses transit_line transit_stop canopy

# Four tilesets, each as PMTiles (web app) and MBTiles (desktop GIS):
#   base             every layer except parcels and canopy
#   base-light       a lighter base for the /light page: no addresses or road polygons, features
#                    only from the zoom where they are legible, simplified at low zooms (see below)
#   property-bounds  parcels (tile layer `parcels`), toggled on in the app
#   trees            canopy tree points (tile layer `canopy`), toggled on in the app
TREE_LAYERS     := canopy
PROPERTY_LAYERS := parcels
BASE_LAYERS     := $(filter-out $(TREE_LAYERS) $(PROPERTY_LAYERS),$(LAYERS))
LIGHT_LAYERS    := $(filter-out addresses roads,$(BASE_LAYERS))
TILESETS        := base base-light property-bounds trees
OUT             := $(foreach t,$(TILESETS),data/$(t).pmtiles data/$(t).mbtiles)

RAW_FILES := $(RAW)/centreline.geojson $(RAW)/roads.geojson $(RAW)/parcels.geojson \
             $(RAW)/addresses.geojson $(RAW)/massing.zip \
             $(RAW)/parks.geojson $(RAW)/neighbourhoods.geojson $(RAW)/water.geojson \
             $(RAW)/ttc_gtfs.zip $(RAW)/landcover2018.zip $(RAW)/municipalities.geojson

.PHONY: all download geojson tiles gpkg world ortho check fields clean refresh deps
all: $(OUT)
# Optional, not part of `all` (slow, ~900 MB): make gpkg
gpkg: $(GPKG)
# Optional, not part of `all`: the base map warped onto the whole world (for the /globe page)
world: data/world.pmtiles data/world.mbtiles data/world.json
# Optional, not part of `all`: current-year aerial imagery as raster tiles (for the /satellite page)
ortho: data/ortho.pmtiles data/ortho.mbtiles
download: $(RAW_FILES)
geojson: $(LAYERS:%=$(GJ)/%.geojson)
tiles: $(LAYERS:%=$(TILES)/%.mbtiles)

# =============================================================================
# Download (files are never re-fetched unless deleted)
# =============================================================================
$(RAW)/centreline.geojson:     ; $(DL) $(SLUG_CENTRELINE) geojson $@
$(RAW)/roads.geojson:          ; $(DL) $(SLUG_ROADS) geojson $@
$(RAW)/parcels.geojson:        ; $(DL) $(SLUG_PARCELS) geojson $@
$(RAW)/addresses.geojson:      ; $(DL) $(SLUG_ADDRESSES) geojson $@
$(RAW)/parks.geojson:          ; $(DL) $(SLUG_PARKS) geojson $@
$(RAW)/neighbourhoods.geojson: ; $(DL) $(SLUG_NEIGHBOURHOODS) geojson $@ '$(RES_NEIGHBOURHOODS)'
$(RAW)/water.geojson:          ; $(DL) $(SLUG_WATER) geojson $@
$(RAW)/massing.zip:            ; $(DL) $(SLUG_MASSING) shp $@ '$(RES_MASSING)'
$(RAW)/ttc_gtfs.zip:           ; $(DL) $(SLUG_TRANSIT) zip $@ '$(RES_TRANSIT)'
$(RAW)/landcover2018.zip:      ; $(DL) $(SLUG_CANOPY) zip $@ '$(RES_CANOPY)'
$(RAW)/municipalities.geojson: ; $(DL) $(SLUG_MUNICIPALITIES) geojson $@

# =============================================================================
# Clean: one GeoJSON per tile layer, only the attributes the style uses
# =============================================================================
MS_OUT = -o $@ format=geojson precision=0.000001

$(GJ)/centreline.geojson: $(RAW)/centreline.geojson | $(GJ)
	$(MAPSHAPER) -i $< \
	  -each 'kind = String(this.properties.FEATURE_CODE_DESC || "").toLowerCase(), label = String(this.properties.LINEAR_NAME_FULL || this.properties.LINEAR_NAME || ""), label = (label == "None" ? "" : label)' \
	  -filter '!/$(NOT_STREET_REGEX)/.test(kind)' \
	  -filter-fields label,kind $(MS_OUT)

# Railways: the centreline's railway classes (left out of the centreline layer itself), minus
# subway / LRT segments, which transit_line already draws
$(GJ)/railway.geojson: $(RAW)/centreline.geojson | $(GJ)
	$(MAPSHAPER) -i $< \
	  -filter '/railway/i.test(String(this.properties.FEATURE_CODE_DESC || "")) && !/subway|lrt/i.test(String(this.properties.LINEAR_NAME_FULL || ""))' \
	  -each 'kind = /major/i.test(FEATURE_CODE_DESC) ? "major" : "minor"' \
	  -filter-fields kind $(MS_OUT)

$(GJ)/roads.geojson: $(RAW)/roads.geojson | $(GJ)
	$(MAPSHAPER) -i $< \
	  -each 'kind = String(this.properties.SUBTYPE_DESC || "road").toLowerCase()' \
	  -filter-fields kind $(MS_OUT)

$(GJ)/parcels.geojson: $(RAW)/parcels.geojson | $(GJ)
	$(MAPSHAPER) -i $< \
	  -each 'kind = String(this.properties.FEATURE_TYPE || "").toLowerCase()' \
	  -filter-fields kind $(MS_OUT)

$(GJ)/addresses.geojson: $(RAW)/addresses.geojson | $(GJ)
	$(MAPSHAPER) -i $< \
	  -each 'num = String(this.properties.ADDRESS_NUMBER || this.properties.LO_NUM || ""), street = String(this.properties.LINEAR_NAME_FULL || "")' \
	  -filter 'num != "" && num != "None" && num != "null"' \
	  -filter-fields num,street $(MS_OUT)

# Parks, clipped to the city (neighbourhood polygons): some green spaces extend past the boundary;
# then the open lake water (the water layer: Lake Ontario, Toronto Harbour) is cut out of them
# (the lake pieces overlap each other, so they are dissolved into one shape before erasing)
$(GJ)/parks.geojson: $(RAW)/parks.geojson $(GJ)/admin.geojson $(GJ)/water.geojson | $(GJ)
	$(MAPSHAPER) -i $(GJ)/water.geojson -dissolve -o $(GJ)/lake_dissolved.tmp.geojson format=geojson
	$(MAPSHAPER) -i $< \
	  -each 'kind = String(this.properties.AREA_CLASS || "").toLowerCase().replace(/_/g, " ")' \
	  -filter-fields kind \
	  -clip $(GJ)/admin.geojson \
	  -erase $(GJ)/lake_dissolved.tmp.geojson $(MS_OUT)
	rm -f $(GJ)/lake_dissolved.tmp.geojson

$(GJ)/admin.geojson: $(RAW)/neighbourhoods.geojson | $(GJ)
	$(MAPSHAPER) -i $< \
	  -each 'label = String(this.properties.AREA_NAME || this.properties.AREA_DESC || "")' \
	  -filter-fields label $(MS_OUT)

# City outline: all neighbourhoods dissolved into one shape, minus the open-water polygons of the
# topographic water (the Islands neighbourhood includes Toronto Harbour), drawn as lines. Only
# open water (OPEN_WATER_REGEX) is removed, so rivers and ponds don't get outlined; tiny gaps
# between neighbourhood polygons are filled first so they don't become outline rings either.
$(GJ)/admin_outline.geojson: $(GJ)/admin.geojson $(RAW)/water.geojson | $(GJ)
	$(MAPSHAPER) -i $(RAW)/water.geojson \
	  -filter '/$(OPEN_WATER_REGEX)/i.test(String(this.properties.WATERBODY_NAME || ""))' \
	  -o $(GJ)/lake_ontario.tmp.geojson format=geojson
	$(MAPSHAPER) -i $(GJ)/admin.geojson \
	  -dissolve \
	  -clean gap-fill-area=$(OUTLINE_MIN_AREA) \
	  -erase $(GJ)/lake_ontario.tmp.geojson \
	  -explode \
	  -filter 'this.area > $(OUTLINE_MIN_AREA)' \
	  -dissolve \
	  -lines \
	  -each 'kind = "city"' -filter-fields kind $(MS_OUT)
	rm -f $(GJ)/lake_ontario.tmp.geojson

# Admin label points, each with a fixed zoom range so the labels shown never depend on the
# viewport: former municipalities from z10 to MUNICIPALITY_LABEL_MAXZOOM, then neighbourhoods
# (largest first, >= ADMIN_LABEL_PX apart at each of ADMIN_LABEL_ZOOMS). `kind` tells them apart.
# resources/label_positions.json can pin a municipality label to a fixed [lon, lat].
$(GJ)/admin_labels.geojson: $(GJ)/admin.geojson $(RAW)/municipalities.geojson scripts/label_rank.mjs \
                            resources/label_positions.json
	$(MAPSHAPER) -i $< -each 'area = Math.round(this.area), kind = "neighbourhood"' -points inner \
	  -o $(GJ)/admin_labels.hoods.tmp.geojson format=geojson precision=0.000001
	$(NODE) scripts/label_rank.mjs $(GJ)/admin_labels.hoods.tmp.geojson $(GJ)/admin_labels.ranked.tmp.geojson \
	  '$(ADMIN_LABEL_ZOOMS)' $(ADMIN_LABEL_PX)
	$(MAPSHAPER) -i $(RAW)/municipalities.geojson \
	  -each 'label = String(AREA_NAME).toLowerCase().replace(/(^|\s)\w/g, function (m) { return m.toUpperCase() }), kind = "municipality"' \
	  -points inner -filter-fields label,kind \
	  -o $(GJ)/admin_labels.munis.tmp.geojson format=geojson precision=0.000001
	jq -s --argjson maxz $(MUNICIPALITY_LABEL_MAXZOOM) \
	  '.[2] as $$pos | {type: "FeatureCollection", features: ((.[0].features | map(. + {tippecanoe: {minzoom: 10, maxzoom: $$maxz}} | if $$pos[.properties.label] then .geometry.coordinates = $$pos[.properties.label] else . end)) + .[1].features)}' \
	  $(GJ)/admin_labels.munis.tmp.geojson $(GJ)/admin_labels.ranked.tmp.geojson resources/label_positions.json > $@
	rm -f $(GJ)/admin_labels.hoods.tmp.geojson $(GJ)/admin_labels.ranked.tmp.geojson $(GJ)/admin_labels.munis.tmp.geojson

# Open lake water: Lake Ontario (clip polygon minus city land) plus the topographic open-water
# polygons (OPEN_WATER_REGEX: Lake Ontario, Toronto Harbour), clipped to WATER_BBOX: the
# topographic "Lake Ontario" polygon reaches far past the city, and the tileset's bounds (which the
# app fits on load) are the union of every layer's extent.
$(GJ)/water.geojson: $(RAW)/water.geojson $(GJ)/admin.geojson resources/lake_clip.geojson | $(GJ)
	$(MAPSHAPER) -i resources/lake_clip.geojson \
	  -erase $(GJ)/admin.geojson \
	  -each 'kind = "lake"' -filter-fields kind -o $(GJ)/lake.tmp.geojson format=geojson
	$(MAPSHAPER) -i $(RAW)/water.geojson \
	  -filter '/$(OPEN_WATER_REGEX)/i.test(String(this.properties.WATERBODY_NAME || ""))' \
	  -each 'kind = "lake"' -filter-fields kind -o $(GJ)/water_topo.tmp.geojson format=geojson
	$(MAPSHAPER) -i $(GJ)/water_topo.tmp.geojson $(GJ)/lake.tmp.geojson combine-files \
	  -merge-layers force -clip bbox=$(WATER_BBOX) $(MS_OUT)
	rm -f $(GJ)/lake.tmp.geojson $(GJ)/water_topo.tmp.geojson

# Inland water: every other topographic water body (rivers, creeks, ponds, reservoirs), clipped to
# the city (neighbourhood polygons): rivers like the Rouge and Etobicoke Creek run past the boundary
$(GJ)/water_inland.geojson: $(RAW)/water.geojson $(GJ)/admin.geojson | $(GJ)
	$(MAPSHAPER) -i $< \
	  -filter '!/$(OPEN_WATER_REGEX)/i.test(String(this.properties.WATERBODY_NAME || ""))' \
	  -each 'name = String(this.properties.WATERBODY_NAME || "").trim(), name = (name == "None" ? "" : name), kind = /river|creek|brook|channel/i.test(name) ? "river" : "pond"' \
	  -filter-fields name,kind -clip $(GJ)/admin.geojson $(MS_OUT)

# Park paths: centreline trails and walkways (PATH_REGEX) inside parks, with any part that runs
# over a road polygon removed, so only paths through the park itself remain
$(GJ)/paths.geojson: $(RAW)/centreline.geojson $(GJ)/parks.geojson $(GJ)/roads.geojson | $(GJ)
	$(MAPSHAPER) -i $(RAW)/centreline.geojson \
	  -filter '/^($(PATH_REGEX))$$/i.test(String(this.properties.FEATURE_CODE_DESC || ""))' \
	  -each 'kind = String(FEATURE_CODE_DESC).toLowerCase(), label = String(this.properties.LINEAR_NAME_FULL || ""), label = (label == "None" ? "" : label)' \
	  -filter-fields kind,label \
	  -clip $(GJ)/parks.geojson \
	  -erase $(GJ)/roads.geojson $(MS_OUT)

# Massing shapefile zip: unzip to a scratch folder, read the first .shp, reproject to WGS84
$(GJ)/massing_open.geojson: $(RAW)/massing.zip | $(GJ)
	rm -rf $(UNZIP)/massing && mkdir -p $(UNZIP)/massing && unzip -oq $< -d $(UNZIP)/massing
	shp=$$(find $(UNZIP)/massing -name '*.shp' | head -1); test -n "$$shp" || { echo "no .shp in $<" >&2; exit 1; }; \
	$(MAPSHAPER) -i "$$shp" -proj wgs84 \
	  -each 'height = Math.round(Number(this.properties.AVG_HEIGHT || this.properties.AVGHEIGHT || this.properties.MAX_HEIGHT || this.properties.HEIGHT || 0) * 10) / 10' \
	  -filter 'height > 0' \
	  -filter-fields height $(MS_OUT)
	rm -rf $(UNZIP)/massing

# Massing = open data buildings + hand-modelled landmarks (resources/landmarks/*.geojson, e.g. the
# CN Tower & SkyDome from the building-blocks editor). Every open data building whose footprint
# intersects a landmark is removed: the buildings are clipped by the merged landmark footprints,
# and any that leave a piece behind are dropped (scripts/add_landmarks.mjs). Landmarks are stacked
# slices with `base` and `top` heights; all features get `height` and `base` (0 for open data).
$(GJ)/massing.geojson: $(GJ)/massing_open.geojson $(LANDMARKS) scripts/add_landmarks.mjs | $(GJ)
	$(MAPSHAPER) -i $(LANDMARKS) combine-files -merge-layers force -dissolve \
	  -o $(GJ)/landmarks_union.tmp.geojson format=geojson
	$(MAPSHAPER) -i $< -each 'mid = this.id' -clip $(GJ)/landmarks_union.tmp.geojson \
	  -filter-fields mid -o $(GJ)/massing_hits.tmp.geojson format=geojson
	$(NODE) scripts/add_landmarks.mjs $< $(GJ)/massing_hits.tmp.geojson $@ $(LANDMARKS)
	rm -f $(GJ)/landmarks_union.tmp.geojson $(GJ)/massing_hits.tmp.geojson

# TTC rapid transit from the GTFS feed: longest shape per line, platforms merged into stations.
# One script run writes both files; transit_stop depends on transit_line to share it.
$(GJ)/transit_line.geojson: $(RAW)/ttc_gtfs.zip scripts/gtfs_transit.mjs | $(GJ)
	rm -rf $(UNZIP)/gtfs && mkdir -p $(UNZIP)/gtfs && unzip -oq $< -d $(UNZIP)/gtfs
	$(NODE) scripts/gtfs_transit.mjs $(UNZIP)/gtfs $@ $(GJ)/transit_stop.geojson '$(TRANSIT_ROUTES)'
	rm -rf $(UNZIP)/gtfs
$(GJ)/transit_stop.geojson: $(GJ)/transit_line.geojson

# Canopy: tree-class polygons from the 2018 Tree Canopy Study, then hypothetical tree points.
# OGR_ORGANIZE_POLYGONS=ONLY_CCW: Esri holes are counter-clockwise, so GDAL can skip its slow
# ring-nesting search (minutes -> seconds on these huge polygons). Reprojection happens before
# any exploding, because GDAL 2.4 sets up the transform again for every output geometry.
$(GJ)/canopy_polygons.geojsons: $(RAW)/landcover2018.zip | $(GJ)
	rm -rf $(UNZIP)/landcover && mkdir -p $(UNZIP)/landcover && unzip -oq $< -d $(UNZIP)/landcover
	ogr2ogr --config OGR_ORGANIZE_POLYGONS ONLY_CCW -f GeoJSONSeq $@ \
	  $(UNZIP)/landcover/LandCover2018.gdb LandCover2018 -where "gridcode = $(CANOPY_GRIDCODE)" \
	  -select gridcode -t_srs EPSG:4326 -lco COORDINATE_PRECISION=6
	rm -rf $(UNZIP)/landcover

$(GJ)/canopy.geojson: $(GJ)/canopy_polygons.geojsons scripts/canopy_trees.mjs
	$(NODE) scripts/canopy_trees.mjs $< $@ $(CANOPY_SPACING) $(CANOPY_SEED)

$(GJ) $(TILES) data:
	mkdir -p $@

# =============================================================================
# Tile: one .mbtiles per layer, zooms matching the minzooms in src/lib/style.js
# =============================================================================
TIPPE = $(TIPPECANOE) --force --quiet --layer=$(basename $(notdir $@)) --output=$@

$(TILES)/water.mbtiles: $(GJ)/water.geojson | $(TILES)
	$(TIPPE) -Z4 -z16 --detect-shared-borders $<
$(TILES)/water_inland.mbtiles: $(GJ)/water_inland.geojson | $(TILES)
	$(TIPPE) -Z8 -z16 --drop-smallest-as-needed $<
$(TILES)/paths.mbtiles: $(GJ)/paths.geojson | $(TILES)
	$(TIPPE) -Z13 -z16 -pk $<
$(TILES)/parks.mbtiles: $(GJ)/parks.geojson | $(TILES)
	$(TIPPE) -Z8 -z16 --drop-smallest-as-needed $<
$(TILES)/roads.mbtiles: $(GJ)/roads.geojson | $(TILES)
	$(TIPPE) -Z10 -z16 --coalesce-densest-as-needed --drop-smallest-as-needed $<
# -pk = --no-tile-size-limit, -pf = --no-feature-limit: keep every feature at every zoom.
# Massing tiles at z10-z12 get large; that is the trade-off for showing buildings early.
# --generate-ids: every parcel gets a feature id, which MapLibre's feature-state (hover) needs
$(TILES)/parcels.mbtiles: $(GJ)/parcels.geojson | $(TILES)
	$(TIPPE) -Z14 -z16 -pk -pf --generate-ids $<
$(TILES)/massing.mbtiles: $(GJ)/massing.geojson | $(TILES)
	$(TIPPE) -Z10 -z16 -pk -pf $<
$(TILES)/admin.mbtiles: $(GJ)/admin.geojson | $(TILES)
	$(TIPPE) -Z8 -z16 --detect-shared-borders $<
$(TILES)/admin_outline.mbtiles: $(GJ)/admin_outline.geojson | $(TILES)
	$(TIPPE) -Z8 -z16 -pk $<
$(TILES)/admin_labels.mbtiles: $(GJ)/admin_labels.geojson | $(TILES)
	$(TIPPE) -Z10 -z14 -r1 $<
$(TILES)/centreline.mbtiles: $(GJ)/centreline.geojson | $(TILES)
	$(TIPPE) -Z8 -z16 -pk $<
$(TILES)/railway.mbtiles: $(GJ)/railway.geojson | $(TILES)
	$(TIPPE) -Z8 -z16 -pk $<
# Only z16 (the style shows address labels from z17, over-zoomed from z16); every address kept
$(TILES)/addresses.mbtiles: $(GJ)/addresses.geojson | $(TILES)
	$(TIPPE) -Z16 -z16 -pk -pf $<
$(TILES)/transit_line.mbtiles: $(GJ)/transit_line.geojson | $(TILES)
	$(TIPPE) -Z8 -z16 -pk $<
$(TILES)/transit_stop.mbtiles: $(GJ)/transit_stop.geojson | $(TILES)
	$(TIPPE) -Z8 -z16 -r1 -pk $<
# ~2.9 million points from z13 (largest tile ~1 MB), none dropped: -r1 turns off point dropping
# below the max zoom, -pk/-pf lift the tile size and feature limits
$(TILES)/canopy.mbtiles: $(GJ)/canopy.geojson | $(TILES)
	$(TIPPE) -Z13 -z16 -r1 -pk -pf $<

# =============================================================================
# Join into the tilesets: PMTiles for the web app, MBTiles for desktop GIS (QGIS etc.)
# =============================================================================
# The attribution statement the Open Government Licence – Toronto asks for, written into every
# tileset's metadata (map viewers that read tileset metadata show it, linked)
ATTRIBUTION := <a href="https://open.toronto.ca/open-data-licence/">Open Government Licence – Toronto</a>.
JOIN = $(TILE_JOIN) --force --no-tile-size-limit --attribution='$(ATTRIBUTION)' --output=$@

data/base.%: $(BASE_LAYERS:%=$(TILES)/%.mbtiles) | data
	$(JOIN) --name='Toronto basemap' $^
	@ls -lh $@
data/property-bounds.%: $(PROPERTY_LAYERS:%=$(TILES)/%.mbtiles) | data
	$(JOIN) --name='Toronto property boundaries' $^
	@ls -lh $@
data/trees.%: $(TREE_LAYERS:%=$(TILES)/%.mbtiles) | data
	$(JOIN) --name='Toronto canopy trees (hypothetical)' $^
	@ls -lh $@

# =============================================================================
# base-light: the base layers minus addresses and road polygons, z8-LIGHT_MAXZOOM. Each feature
# gets a minimum zoom first (scripts/light_prep.mjs): polygons from the zoom where they are about
# LIGHT_MIN_PX pixels across (smaller ones are dropped), the centreline by road class, buildings
# from z14 only. Tippecanoe then simplifies hard at low zooms only (-S, --simplify-only-low-zooms).
# =============================================================================
LIGHT           := tmp/light
LIGHT_MAXZOOM   := 14
LIGHT_MIN_PX    := 3
LIGHT_PREP                := --min 8
LIGHT_PREP_water          := --min 8 --area $(LIGHT_MIN_PX)
LIGHT_PREP_water_inland   := --min 8 --area $(LIGHT_MIN_PX)
LIGHT_PREP_parks          := --min 8 --area $(LIGHT_MIN_PX)
LIGHT_PREP_paths          := --min 14
LIGHT_PREP_massing        := --min 14 --area 2
LIGHT_PREP_centreline     := --min 8 --roads
LIGHT_TIPPE     := -Z8 -z$(LIGHT_MAXZOOM) -S 4 --simplify-only-low-zooms --no-tiny-polygon-reduction -r1 -pk

.SECONDARY: $(LIGHT_LAYERS:%=$(LIGHT)/geojson/%.geojson) $(LIGHT_LAYERS:%=$(LIGHT)/tiles/%.mbtiles)

$(LIGHT)/geojson/%.geojson: $(GJ)/%.geojson scripts/light_prep.mjs
	mkdir -p $(@D)
	$(NODE) scripts/light_prep.mjs $< $@ --maxzoom $(LIGHT_MAXZOOM) $(or $(LIGHT_PREP_$*),$(LIGHT_PREP))

$(LIGHT)/tiles/%.mbtiles: $(LIGHT)/geojson/%.geojson
	mkdir -p $(@D)
	$(TIPPECANOE) --force --quiet --layer=$* --output=$@ $(LIGHT_TIPPE) $<

data/base-light.%: $(LIGHT_LAYERS:%=$(LIGHT)/tiles/%.mbtiles) | data
	$(JOIN) --name='Toronto basemap (light)' $^
	@ls -lh $@

# =============================================================================
# Optional: `make world` -> data/world.pmtiles + data/world.json
# Every base layer warped so the city spans the Web Mercator world west to east (scripts/world_warp.mjs):
# rotated by WORLD_BEARING so that direction points up, then scaled uniformly to the world's width
# (centred on the equator; the city covers lat +-67.5, the poles stay blank).
# The city is magnified ~2^9.4, so original z16 detail lands at world z7 (WORLD_MAXZOOM).
# world.json holds the transform, incl. zoomShift, which the /globe page uses to shift the style.
# =============================================================================
WORLD           := tmp/world
WORLD_LAYERS    := $(BASE_LAYERS)
WORLD_BEARING   := -16.5
WORLD_MAXZOOM   := 7
WORLD_CLIP      := -180,-85.0511288,180,85.0511288
# Layers with per-feature tippecanoe zooms: skip the mapshaper clip, which would drop them
WORLD_NOCLIP    := admin_labels
# Tippecanoe flags per world layer (WORLD_FLAGS_<layer>), else WORLD_FLAGS
WORLD_FLAGS                := --drop-densest-as-needed --coalesce-densest-as-needed
WORLD_FLAGS_admin_labels   := -r1 -pk
WORLD_FLAGS_transit_stop   := -r1 -pk
WORLD_FLAGS_transit_line   := -pk
WORLD_FLAGS_admin_outline  := -pk

# Keep the warped GeoJSON and per-layer tiles (make would delete these chained intermediates)
.SECONDARY: $(WORLD_LAYERS:%=$(WORLD)/geojson/%.geojson) $(WORLD_LAYERS:%=$(WORLD)/tiles/%.mbtiles)

$(WORLD)/params.json: $(GJ)/admin.geojson scripts/world_warp.mjs
	mkdir -p $(WORLD)/geojson $(WORLD)/tiles
	$(NODE) scripts/world_warp.mjs params $< $(WORLD_BEARING) $@

$(WORLD)/geojson/%.geojson: $(GJ)/%.geojson $(WORLD)/params.json scripts/world_warp.mjs
	mkdir -p $(@D)
	$(NODE) scripts/world_warp.mjs warp $(WORLD)/params.json $< $@.tmp
	$(if $(filter $*,$(WORLD_NOCLIP)),mv $@.tmp $@,$(MAPSHAPER) -i $@.tmp -clip bbox=$(WORLD_CLIP) -o $@ format=geojson precision=0.0000001 && rm -f $@.tmp)

$(WORLD)/tiles/%.mbtiles: $(WORLD)/geojson/%.geojson
	mkdir -p $(@D)
	$(TIPPECANOE) --force --quiet --layer=$* --output=$@ -Z0 -z$(WORLD_MAXZOOM) \
	  $(or $(WORLD_FLAGS_$*),$(WORLD_FLAGS)) $<

data/world.%: $(WORLD_LAYERS:%=$(WORLD)/tiles/%.mbtiles) | data
	$(TILE_JOIN) --force --no-tile-size-limit --attribution='$(ATTRIBUTION)' --output=$@ \
	  --name='Toronto, scaled to span the world' $^
	@ls -lh $@

data/world.json: $(WORLD)/params.json | data
	jq --argjson maxzoom $(WORLD_MAXZOOM) '. + {maxzoom: $$maxzoom}' $< > $@

# =============================================================================
# Optional: `make ortho` -> data/ortho.pmtiles, the City's current-year orthoimagery as WEBP raster
# tiles. resources/ortho_wms.xml describes the City's Web Mercator tile cache to GDAL as one raster
# (read no deeper than its level 17, ~1.2 m/px); gdal_translate copies the ORTHO_BBOX window into a
# local GeoTIFF; gdalwarp masks that to the neighbourhood boundaries (transparent outside, via an
# alpha band, hence WEBP rather than JPEG); rio pmtiles (rio-pmtiles, in a local Python venv)
# writes 512 px tiles at MapLibre zooms ORTHO_ZOOMS, whose top zoom holds exactly level-17 detail.
# Fetched tiles are cached in tmp/ortho/cache, so rebuilding doesn't fetch them again.
# (Masking straight from the web source with gdalwarp stalls in GDAL 2.4's WMS block reads; copying
# to a local file first is a plain block copy and takes minutes.)
# =============================================================================
ORTHO           := tmp/ortho
ORTHO_BBOX      := -79.645 43.860 -79.110 43.575
ORTHO_ZOOMS     := 9..16
ORTHO_QUALITY   := 80
PYTHON          ?= python3
VENV            := .venv
RIO             := $(VENV)/bin/rio

$(RIO):
	$(PYTHON) -m venv $(VENV)
	$(VENV)/bin/pip install --quiet --upgrade pip
	$(VENV)/bin/pip install --quiet rio-pmtiles

# The city's window of the imagery, copied to a local tiled GeoTIFF (fetching any uncached tiles)
$(ORTHO)/ortho.tif: resources/ortho_wms.xml
	mkdir -p $(@D)
	gdal_translate -q -projwin_srs EPSG:4326 -projwin $(ORTHO_BBOX) \
	  -co TILED=YES -co COMPRESS=DEFLATE -co PREDICTOR=2 -co BIGTIFF=IF_SAFER $< $@

# Mask to the city: everything outside the neighbourhood polygons becomes transparent (alpha band).
# Overviews let rio pmtiles read low zooms quickly instead of downsampling full resolution each time.
$(ORTHO)/ortho_masked.tif: $(ORTHO)/ortho.tif $(GJ)/admin.geojson
	gdalwarp -q -overwrite -multi -wo NUM_THREADS=ALL_CPUS -cutline $(GJ)/admin.geojson -dstalpha \
	  -co TILED=YES -co COMPRESS=DEFLATE -co PREDICTOR=2 -co BIGTIFF=IF_SAFER $< $@
	gdaladdo -q -r average $@ 2 4 8 16 32 64 128

data/ortho.pmtiles: $(ORTHO)/ortho_masked.tif | $(RIO) data
	$(RIO) pmtiles $< $@ --format WEBP --rgba --tile-size 512 --zoom-levels $(ORTHO_ZOOMS) \
	  --co QUALITY=$(ORTHO_QUALITY) --baselayer \
	  --name 'Toronto orthoimagery (current year)' \
	  --description 'City of Toronto current-year orthorectified aerial imagery' \
	  --attribution '$(ATTRIBUTION)'
	@ls -lh $@

# The same tiles as an MBTiles file (for desktop GIS and tile servers), copied from the PMTiles
data/ortho.mbtiles: data/ortho.pmtiles | $(RIO)
	rm -f $@
	$(VENV)/bin/pmtiles-convert $< $@
	sqlite3 $@ "DELETE FROM metadata WHERE name IN ('format', 'type'); INSERT INTO metadata (name, value) VALUES ('format', 'webp'), ('type', 'baselayer')"
	@ls -lh $@

# Optional GeoPackage of the cleaned layers (not tiles), one table per layer, WGS84.
# Opens in ArcMap 10.2+, ArcGIS Pro and QGIS. Not built by `make all`; run `make gpkg`.
$(GPKG): $(LAYERS:%=$(GJ)/%.geojson) | data
	rm -f $@
	for l in $(LAYERS); do \
	  ogr2ogr -f GPKG $$( [ -f $@ ] && echo -update ) -gt 65536 -nlt PROMOTE_TO_MULTI \
	    -nln $$l $@ $(GJ)/$$l.geojson || exit 1; \
	  echo "  + $$l"; \
	done
	@ls -lh $@

# =============================================================================
# Helpers
# =============================================================================
check:
	bash scripts/ckan_check.sh $(SLUGS)

deps:
	@for t in curl jq unzip ogr2ogr $(MAPSHAPER) $(TIPPECANOE) $(TILE_JOIN); do \
	  command -v $$t >/dev/null || { echo "missing: $$t" >&2; exit 1; }; done
	@$(MAPSHAPER) -v >/dev/null 2>&1 || { echo "$(MAPSHAPER) fails to run (wrong Node? run: nvm use)" >&2; exit 1; }
	@echo "all tools found"

fields:
	@for f in $(RAW)/*.geojson; do \
	  [ -f "$$f" ] || continue; echo "== $$f"; \
	  head -c 20000 "$$f" | grep -o '"properties": *{[^}]*}' | sed -n 2p; done
	@for z in $(RAW)/*.zip; do \
	  [ -f "$$z" ] || continue; echo "== $$z"; d=$$(mktemp -d); \
	  unzip -oq "$$z" '*.dbf' -d "$$d" && $(MAPSHAPER) -i "$$(find "$$d" -name '*.dbf' | head -1)" -info 2>&1 | sed -n '/Attribute data/,$$p'; \
	  rm -rf "$$d"; done

clean:
	rm -rf $(GJ) $(TILES) $(UNZIP) $(WORLD) $(LIGHT) $(OUT) $(GPKG) data/world.pmtiles data/world.mbtiles data/world.json

refresh: clean
	rm -rf $(RAW)
	$(MAKE) all
