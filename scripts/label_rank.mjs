#!/usr/bin/env node
// Give each label point a fixed minimum zoom, so label thinning is decided once at build time
// instead of by MapLibre's viewport-dependent collision (which makes labels jump when panning).
//
// usage: node label_rank.mjs <in.geojson> <out.geojson> [zooms] [min_px]
//
//   in.geojson  Points with a numeric `area` property (bigger = more important)
//   zooms       comma-separated zoom levels to thin at, default 10,11,12
//   min_px      minimum distance between labels in screen pixels at each of those zooms, default 150
//
// Labels are taken largest first. At each zoom, a label is kept if it is at least min_px from every
// label already kept (including those from lower zooms); it then gets that zoom as its minzoom.
// Labels never kept get the next zoom after the last one. Output: same points with `area` removed
// and a `tippecanoe: { minzoom }` member, which tippecanoe uses to leave the label out of lower zooms.
import { readFileSync, writeFileSync } from 'node:fs';

const [input, output, zoomsArg = '10,11,12', pxArg = '150'] = process.argv.slice(2);
if (!input || !output) {
	console.error('usage: label_rank.mjs <in.geojson> <out.geojson> [zooms] [min_px]');
	process.exit(1);
}
const zooms = zoomsArg.split(',').map(Number);
const MIN_PX = Number(pxArg);

const fc = JSON.parse(readFileSync(input, 'utf8'));
const lat0 = fc.features[0]?.geometry.coordinates[1] ?? 43.7;
const KX = 111320 * Math.cos((lat0 * Math.PI) / 180);
const KY = 110574;
// MapLibre ground resolution (512 px tiles)
const metresPerPixel = (z) => (40075016.686 * Math.cos((lat0 * Math.PI) / 180)) / (512 * 2 ** z);

const labels = fc.features
	.map((f) => ({ f, x: f.geometry.coordinates[0] * KX, y: f.geometry.coordinates[1] * KY, area: +f.properties.area || 0 }))
	.sort((a, b) => b.area - a.area);

const kept = [];
const counts = {};
for (const z of zooms) {
	const minD2 = (MIN_PX * metresPerPixel(z)) ** 2;
	for (const l of labels) {
		if (l.minzoom !== undefined) continue;
		if (kept.every((k) => (k.x - l.x) ** 2 + (k.y - l.y) ** 2 >= minD2)) {
			l.minzoom = z;
			kept.push(l);
		}
	}
	counts[z] = kept.length;
}
const last = zooms[zooms.length - 1] + 1;
for (const l of labels) {
	if (l.minzoom === undefined) l.minzoom = last;
	delete l.f.properties.area;
	l.f.tippecanoe = { minzoom: l.minzoom };
}
counts[last] = labels.length;

writeFileSync(output, JSON.stringify(fc));
console.log(
	'labels shown from: ' + Object.entries(counts).map(([z, n]) => `z${z}: ${n}`).join(', ')
);
