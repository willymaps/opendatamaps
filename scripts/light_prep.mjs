#!/usr/bin/env node
// Prepare a layer for the base-light tileset: give every feature a minimum zoom
// (tippecanoe's per-feature `tippecanoe.minzoom`) so only what is legible at a zoom is tiled there.
//
// usage: node light_prep.mjs <in.geojson> <out.geojson> [--min Z] [--area PX] [--roads] [--maxzoom Z]
//
//   --min Z      no feature before zoom Z
//   --area PX    polygons appear from the zoom where they are about PX pixels across
//                (sqrt of their area, at MapLibre's 512 px tiles); smaller ones wait for higher zooms
//   --roads      centreline: minimum zoom by road class (`kind`), see ROAD_MINZOOM below
//   --maxzoom Z  the tileset's max zoom (default 14): features whose minimum zoom is above it are
//                dropped entirely, so polygons too small to see even at Z are removed
//
// An existing tippecanoe.minzoom (e.g. the admin label ranking) is kept if it is higher.
import { readFileSync, writeFileSync } from 'node:fs';

const args = process.argv.slice(2);
const [input, output] = args;
if (!input || !output) {
	console.error('usage: light_prep.mjs <in.geojson> <out.geojson> [--min Z] [--area PX] [--roads] [--maxzoom Z]');
	process.exit(1);
}
const opt = (name, fallback) => {
	const i = args.indexOf(name);
	return i === -1 ? fallback : Number(args[i + 1]);
};
const MIN = opt('--min', 0);
const AREA_PX = opt('--area', 0);
const MAXZOOM = opt('--maxzoom', 14);
const ROADS = args.includes('--roads');

// Centreline FEATURE_CODE_DESC (lower case) -> first zoom it is shown at
const ROAD_MINZOOM = {
	expressway: 8,
	'expressway ramp': 9,
	'major arterial': 9,
	'major arterial ramp': 11,
	'minor arterial': 10,
	'minor arterial ramp': 11,
	collector: 12,
	'collector ramp': 12,
	busway: 12,
	local: 13,
	'access road': 13
	// everything else (laneway, trail, walkway, other, pending, ...): 14
};

const LAT0 = (43.7 * Math.PI) / 180;
const KX = 111320 * Math.cos(LAT0);
const KY = 110574;
const MPP0 = (40075016.686 * Math.cos(LAT0)) / 512; // metres per pixel at z0

// Area in m2 of a Polygon / MultiPolygon (outer rings minus holes), local planar approximation
function ringArea(ring) {
	let a = 0;
	for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
		a += ring[j][0] * KX * ring[i][1] * KY - ring[i][0] * KX * ring[j][1] * KY;
	}
	return Math.abs(a) / 2;
}
function area(g) {
	if (!g) return 0;
	const poly = (rings) => rings.reduce((s, r, i) => s + (i === 0 ? ringArea(r) : -ringArea(r)), 0);
	if (g.type === 'Polygon') return poly(g.coordinates);
	if (g.type === 'MultiPolygon') return g.coordinates.reduce((s, p) => s + poly(p), 0);
	return null; // not a polygon
}

const fc = JSON.parse(readFileSync(input, 'utf8'));
let dropped = 0;
const features = [];
for (const f of fc.features) {
	let z = Math.max(MIN, f.tippecanoe?.minzoom ?? 0);
	if (AREA_PX) {
		const a = area(f.geometry);
		if (a !== null) {
			// side length in px at zoom z = sqrt(a) / (MPP0 / 2^z)  >=  AREA_PX
			z = Math.max(z, a > 0 ? Math.ceil(Math.log2((AREA_PX * MPP0) / Math.sqrt(a))) : Infinity);
		}
	}
	if (ROADS) z = Math.max(z, ROAD_MINZOOM[String(f.properties?.kind ?? '').toLowerCase()] ?? 14);
	if (z > MAXZOOM) {
		dropped++;
		continue;
	}
	features.push({ ...f, tippecanoe: { ...(f.tippecanoe ?? {}), minzoom: Math.max(0, z) } });
}
writeFileSync(output, JSON.stringify({ type: 'FeatureCollection', features }));

const byZoom = {};
for (const f of features) byZoom[f.tippecanoe.minzoom] = (byZoom[f.tippecanoe.minzoom] ?? 0) + 1;
console.log(
	`${output.split('/').pop()}: kept ${features.length}, dropped ${dropped}; from zoom ` +
		Object.entries(byZoom).map(([z, n]) => `${z}:${n}`).join(' ')
);
