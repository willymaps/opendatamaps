#!/usr/bin/env node
// Build rapid transit lines and stations from an unzipped TTC GTFS feed.
//
// usage: node gtfs_transit.mjs <gtfs-dir> <lines.geojson> <stops.geojson> [route refs]
//
//   route refs  comma-separated route_short_name values (default 1,2,4,5,6)
//
// lines.geojson  one LineString per route (its longest shape): ref, name
// stops.geojson  one Point per station, platforms merged by name: name, lines ("1,2")
import { createReadStream, writeFileSync } from 'node:fs';
import { createInterface } from 'node:readline';
import { join } from 'node:path';

const [dir, linesOut, stopsOut, refsArg = '1,2,4,5,6'] = process.argv.slice(2);
if (!dir || !linesOut || !stopsOut) {
	console.error('usage: gtfs_transit.mjs <gtfs-dir> <lines.geojson> <stops.geojson> [refs]');
	process.exit(1);
}
const REFS = new Set(refsArg.split(','));

// Minimal CSV line parser (GTFS fields may be quoted and contain commas)
function parseLine(line) {
	const out = [];
	let cur = '';
	let q = false;
	for (let i = 0; i < line.length; i++) {
		const c = line[i];
		if (q) {
			if (c === '"' && line[i + 1] === '"') { cur += '"'; i++; }
			else if (c === '"') q = false;
			else cur += c;
		} else if (c === '"') q = true;
		else if (c === ',') { out.push(cur); cur = ''; }
		else cur += c;
	}
	out.push(cur);
	return out;
}

// Stream a GTFS table, calling fn(row) with an object per line
async function eachRow(file, fn) {
	const rl = createInterface({ input: createReadStream(join(dir, file)), crlfDelay: Infinity });
	let head = null;
	for await (const raw of rl) {
		const line = raw.replace(/^﻿/, '');
		if (!line) continue;
		const v = parseLine(line);
		if (!head) { head = v; continue; }
		const row = {};
		head.forEach((h, i) => (row[h] = v[i]));
		fn(row);
	}
}

// 1. Routes to keep
const routes = new Map(); // route_id -> { ref, name }
await eachRow('routes.txt', (r) => {
	if (REFS.has(r.route_short_name)) routes.set(r.route_id, { ref: r.route_short_name, name: r.route_long_name });
});

// 2. Trips of those routes, and the shapes they use
const tripRoute = new Map(); // trip_id -> ref
const routeShapes = new Map(); // ref -> Set(shape_id)
await eachRow('trips.txt', (t) => {
	const r = routes.get(t.route_id);
	if (!r) return;
	tripRoute.set(t.trip_id, r.ref);
	if (!routeShapes.has(r.ref)) routeShapes.set(r.ref, new Set());
	if (t.shape_id) routeShapes.get(r.ref).add(t.shape_id);
});

// 3. Shape points for the shapes in use
const wanted = new Set([...routeShapes.values()].flatMap((s) => [...s]));
const shapes = new Map(); // shape_id -> [[seq, lon, lat]]
await eachRow('shapes.txt', (p) => {
	if (!wanted.has(p.shape_id)) return;
	if (!shapes.has(p.shape_id)) shapes.set(p.shape_id, []);
	shapes.get(p.shape_id).push([+p.shape_pt_sequence, +p.shape_pt_lon, +p.shape_pt_lat]);
});

// Longest shape per route = the full line end to end
const lineLength = (pts) => {
	let d = 0;
	for (let i = 1; i < pts.length; i++) d += Math.hypot(pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1]);
	return d;
};
const lineFeatures = [];
for (const [, r] of routes) {
	let best = null;
	for (const id of routeShapes.get(r.ref) ?? []) {
		const pts = (shapes.get(id) ?? []).sort((a, b) => a[0] - b[0]).map(([, x, y]) => [x, y]);
		const len = lineLength(pts);
		if (!best || len > best.len) best = { pts, len };
	}
	if (!best) continue;
	lineFeatures.push({
		type: 'Feature',
		properties: { ref: r.ref, name: r.name },
		geometry: { type: 'LineString', coordinates: best.pts }
	});
}

// 4. Stops served by those trips (stop_times is large: stream it)
const stopLines = new Map(); // stop_id -> Set(ref)
await eachRow('stop_times.txt', (st) => {
	const ref = tripRoute.get(st.trip_id);
	if (!ref) return;
	if (!stopLines.has(st.stop_id)) stopLines.set(st.stop_id, new Set());
	stopLines.get(st.stop_id).add(ref);
});

// 5. Merge platforms into stations by name: everything from " Station" on is dropped
//    ("St George Station - Northbound Platform", "Avenue Station Eastbound Platform")
const stationName = (n) =>
	n.replace(/\s+Station\b.*$/i, '').replace(/\s+-\s+[^-]*Platform$/i, '').trim();
const stations = new Map(); // name -> { lon, lat, n, lines }
await eachRow('stops.txt', (s) => {
	const lines = stopLines.get(s.stop_id);
	if (!lines) return;
	const name = stationName(s.stop_name);
	const st = stations.get(name) ?? { lon: 0, lat: 0, n: 0, lines: new Set() };
	st.lon += +s.stop_lon;
	st.lat += +s.stop_lat;
	st.n += 1;
	lines.forEach((l) => st.lines.add(l));
	stations.set(name, st);
});
const stopFeatures = [...stations].map(([name, s]) => ({
	type: 'Feature',
	properties: { name, lines: [...s.lines].sort().join(',') },
	geometry: { type: 'Point', coordinates: [+(s.lon / s.n).toFixed(6), +(s.lat / s.n).toFixed(6)] }
}));

const fc = (features) => JSON.stringify({ type: 'FeatureCollection', features });
writeFileSync(linesOut, fc(lineFeatures));
writeFileSync(stopsOut, fc(stopFeatures));
console.log(`transit: ${lineFeatures.length} lines, ${stopFeatures.length} stations`);
