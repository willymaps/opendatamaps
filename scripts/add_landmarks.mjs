#!/usr/bin/env node
// Merge hand-modelled landmarks into the open data massing layer.
//
// usage: node add_landmarks.mjs <massing_open.geojson> <hits.geojson> <out.geojson> <landmark.geojson>...
//
//   massing_open  open data buildings (Points/Polygons with `height`)
//   hits          the open data buildings clipped by the landmark footprints, each carrying `mid`:
//                 its index in massing_open (mapshaper's this.id). Any building listed here
//                 overlaps a landmark and is removed.
//   landmarks     building-blocks editor exports: stacked slices with `base` and `top` (metres)
//
// Output: the remaining open data buildings with `height` and `base: 0`, then every landmark
// slice with `height` = its top and `base` = its bottom, so they can be extruded in 3D.
import { readFileSync, writeFileSync } from 'node:fs';

const [openFile, hitsFile, outFile, ...landmarkFiles] = process.argv.slice(2);
if (!openFile || !hitsFile || !outFile) {
	console.error('usage: add_landmarks.mjs <massing_open.geojson> <hits.geojson> <out.geojson> <landmark.geojson>...');
	process.exit(1);
}
const round = (v) => Math.round(Number(v) * 10) / 10;

const open = JSON.parse(readFileSync(openFile, 'utf8'));
const hits = new Set(JSON.parse(readFileSync(hitsFile, 'utf8')).features.map((f) => f.properties.mid));

const features = open.features
	.filter((_, i) => !hits.has(i))
	.map((f) => ({ ...f, properties: { height: f.properties.height, base: 0 } }));

let added = 0;
for (const file of landmarkFiles) {
	for (const f of JSON.parse(readFileSync(file, 'utf8')).features) {
		const top = round(f.properties.top ?? f.properties.height ?? 0);
		const base = round(f.properties.base ?? 0);
		if (top <= base) continue;
		features.push({ type: 'Feature', properties: { height: top, base }, geometry: f.geometry });
		added++;
	}
}

writeFileSync(outFile, JSON.stringify({ type: 'FeatureCollection', features }));
console.log(
	`massing: removed ${hits.size} open data buildings under landmarks, added ${added} landmark slices ` +
		`from ${landmarkFiles.length} file(s); ${features.length} features`
);
