#!/usr/bin/env node
// Scatter hypothetical trees inside tree-canopy polygons.
//
// usage: node canopy_trees.mjs <canopy.geojsons> <trees.geojson> [spacing_m] [seed]
//
//   canopy.geojsons  newline-delimited GeoJSON (one Feature per line), WGS84 polygons
//   spacing_m        grid spacing in metres, default 8 (at most one tree per spacing x spacing cell)
//   seed             random seed, default 1 (same seed + same input = same trees)
//
// Output: a GeoJSON FeatureCollection of Points with `tid` (1, 2, 3...) and `dbh` (random int 0-100).
//
// Placement is a jittered grid with a minimum distance (a cheap Poisson-disk approximation):
// each grid row is intersected with the polygons (even-odd rule, so holes stay empty); each cell
// inside gets one random candidate, retried up to TRIES times, rejected if closer than
// 0.7 x spacing to an already placed tree. Trees therefore look scattered but never clump.
import { createReadStream, openSync, writeSync, closeSync } from 'node:fs';
import { createInterface } from 'node:readline';

const [input, output, spacingArg = '8', seedArg = '1'] = process.argv.slice(2);
if (!input || !output) {
	console.error('usage: canopy_trees.mjs <canopy.geojsons> <trees.geojson> [spacing_m] [seed]');
	process.exit(1);
}
const S = Number(spacingArg); // cell size, metres
const MIN_D2 = (0.7 * S) ** 2; // squared minimum distance between trees
const TRIES = 4;

// Seeded PRNG (mulberry32)
let seed = Number(seedArg) >>> 0;
const rand = () => {
	seed = (seed + 0x6d2b79f5) >>> 0;
	let t = seed;
	t = Math.imul(t ^ (t >>> 15), t | 1);
	t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
	return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
};

// Local equirectangular metres around Toronto: accurate to well under 1% across the city
const LAT0 = (43.7 * Math.PI) / 180;
const KX = 111320 * Math.cos(LAT0);
const KY = 110574;

// Placed trees, hashed by grid cell, for the minimum-distance check (shared across features)
const OFF = 2 ** 21;
const cellKey = (r, c) => (r + OFF) * 2 ** 22 + (c + OFF);
const placed = new Map(); // cellKey -> [x, y]
function tooClose(x, y, r, c) {
	for (let dr = -1; dr <= 1; dr++) {
		for (let dc = -1; dc <= 1; dc++) {
			const p = placed.get(cellKey(r + dr, c + dc));
			if (p && (p[0] - x) ** 2 + (p[1] - y) ** 2 < MIN_D2) return true;
		}
	}
	return false;
}

// Buffered output
const fd = openSync(output, 'w');
let buf = '{"type":"FeatureCollection","features":[\n';
let tid = 0;
function emit(x, y) {
	tid++;
	const dbh = Math.floor(rand() * 101);
	const lon = (x / KX).toFixed(6);
	const lat = (y / KY).toFixed(6);
	buf += `${tid > 1 ? ',\n' : ''}{"type":"Feature","properties":{"tid":${tid},"dbh":${dbh}},"geometry":{"type":"Point","coordinates":[${lon},${lat}]}}`;
	if (buf.length > 1 << 20) { writeSync(fd, buf); buf = ''; }
}

// Rings of a Polygon / MultiPolygon geometry
function* rings(g) {
	if (!g) return;
	if (g.type === 'Polygon') yield* g.coordinates;
	else if (g.type === 'MultiPolygon') for (const p of g.coordinates) yield* p;
}

// Each grid row is sampled by SUB scanlines; a tree is placed exactly on one of them, inside
// an interval the even-odd rule proved to be canopy, so every tree falls inside a polygon.
const SUB = 4;
const H = S / SUB; // scanline spacing

function scatter(geometry) {
	// 1. Scanline crossings: scanline q is the horizontal line y = (q + 0.5) * H
	const lines = new Map(); // q -> [x crossings]
	for (const ring of rings(geometry)) {
		let px = ring[0][0] * KX;
		let py = ring[0][1] * KY;
		for (let i = 1; i < ring.length; i++) {
			const x = ring[i][0] * KX;
			const y = ring[i][1] * KY;
			if (y !== py) {
				const ya = Math.min(y, py);
				const yb = Math.max(y, py);
				// scanlines that fall in [ya, yb)
				for (let q = Math.ceil(ya / H - 0.5); (q + 0.5) * H < yb; q++) {
					const qy = (q + 0.5) * H;
					let list = lines.get(q);
					if (!list) lines.set(q, (list = []));
					list.push(px + ((qy - py) * (x - px)) / (y - py));
				}
			}
			px = x;
			py = y;
		}
	}
	// 2. Inside segments (even-odd) cut per grid cell: cell (r, c) -> [[lo, hi, y], ...]
	const cells = new Map();
	for (const [q, xs] of lines) {
		xs.sort((a, b) => a - b);
		const r = Math.floor(q / SUB);
		const y = (q + 0.5) * H;
		for (let i = 0; i + 1 < xs.length; i += 2) {
			for (let c = Math.floor(xs[i] / S); c * S < xs[i + 1]; c++) {
				const lo = Math.max(c * S, xs[i]);
				const hi = Math.min((c + 1) * S, xs[i + 1]);
				if (hi <= lo) continue;
				const key = cellKey(r, c);
				let segs = cells.get(key);
				if (!segs) cells.set(key, (segs = { r, c, list: [], len: 0 }));
				segs.list.push([lo, hi, y]);
				segs.len += hi - lo;
			}
		}
	}
	// 3. One tree per cell: random point on the cell's canopy segments (length-weighted),
	//    retried if too close to a neighbour
	for (const [key, { r, c, list, len }] of cells) {
		if (placed.has(key)) continue;
		for (let t = 0; t < TRIES; t++) {
			let d = rand() * len;
			let seg = list[0];
			for (const s of list) {
				seg = s;
				if (d < s[1] - s[0]) break;
				d -= s[1] - s[0];
			}
			const x = seg[0] + Math.min(d, seg[1] - seg[0]);
			const y = seg[2];
			if (!tooClose(x, y, r, c)) {
				placed.set(key, [x, y]);
				emit(x, y);
				break;
			}
		}
	}
}

const rl = createInterface({ input: createReadStream(input), crlfDelay: Infinity });
let features = 0;
for await (const line of rl) {
	const s = line.replace(/^\x1e/, '').trim(); // allow RFC 8142 record separators
	if (!s) continue;
	scatter(JSON.parse(s).geometry);
	features++;
}
buf += '\n]}\n';
writeSync(fd, buf);
closeSync(fd);
console.log(`canopy: ${tid} trees from ${features} canopy features (spacing ${S} m, seed ${seedArg})`);
