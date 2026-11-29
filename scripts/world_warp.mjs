#!/usr/bin/env node
// Warp Toronto onto the Web Mercator world: rotate the city square and scale it up proportionally
// until its west and east edges reach the world's (lon -180 / 180), centred on the equator. The
// city is wider than it is tall, so it covers a band around the equator and the poles stay blank.
// For the `make world` tileset.
//
// The transform is a similarity in Web Mercator metres (rotate, then one uniform scale), so
// shapes keep their proportions in Mercator, straight lines stay straight and tiles stay valid.
//
//   node world_warp.mjs params <city.geojson> <bearing_deg> <params.json>
//       Derive the transform from the city polygons: rotate by the map bearing so that direction
//       points up, then scale the rotated extent to the world's width. Also records zoomShift: how
//       many zoom levels the city has been magnified by (log2 of the scale).
//
//   node world_warp.mjs warp <params.json> <in.geojson> <out.geojson>
//       Apply it to a GeoJSON FeatureCollection. Per-feature tippecanoe minzoom/maxzoom (the admin
//       label ranking) are shifted down by floor(zoomShift). Features may land slightly outside the
//       world (e.g. lake water beyond the city edge); clip the output afterwards.
import { readFileSync, writeFileSync } from 'node:fs';

const R = 6378137;
const HALF = Math.PI * R; // half the width of the Web Mercator world, in metres
const toX = (lon) => (R * lon * Math.PI) / 180;
const toY = (lat) => R * Math.log(Math.tan(Math.PI / 4 + (lat * Math.PI) / 360));
const toLon = (x) => ((x / R) * 180) / Math.PI;
const toLat = (y) => ((2 * Math.atan(Math.exp(y / R)) - Math.PI / 2) * 180) / Math.PI;

// Visit every [lon, lat] position of a geometry
function eachPosition(geom, fn) {
	if (!geom) return;
	const walk = (c) => (typeof c[0] === 'number' ? fn(c) : c.forEach(walk));
	if (geom.type === 'GeometryCollection') geom.geometries.forEach((g) => eachPosition(g, fn));
	else walk(geom.coordinates);
}

const [mode, ...args] = process.argv.slice(2);

if (mode === 'params') {
	const [cityFile, bearingArg, outFile] = args;
	const city = JSON.parse(readFileSync(cityFile, 'utf8'));
	const theta = (Number(bearingArg) * Math.PI) / 180;
	const pts = [];
	city.features.forEach((f) => eachPosition(f.geometry, ([lon, lat]) => pts.push([toX(lon), toY(lat)])));
	const cx = (Math.min(...pts.map((p) => p[0])) + Math.max(...pts.map((p) => p[0]))) / 2;
	const cy = (Math.min(...pts.map((p) => p[1])) + Math.max(...pts.map((p) => p[1]))) / 2;
	const cos = Math.cos(theta);
	const sin = Math.sin(theta);
	const rot = pts.map(([x, y]) => [(x - cx) * cos - (y - cy) * sin, (x - cx) * sin + (y - cy) * cos]);
	const bbox = [
		Math.min(...rot.map((p) => p[0])),
		Math.min(...rot.map((p) => p[1])),
		Math.max(...rot.map((p) => p[0])),
		Math.max(...rot.map((p) => p[1]))
	];
	// One uniform scale: the rotated city's width becomes the world's width
	const scale = (2 * HALF) / (bbox[2] - bbox[0]);
	// sx = sy = scale (kept as separate keys for the app, which reads sx)
	const params = {
		bearing: Number(bearingArg),
		center: [cx, cy],
		bbox,
		scale,
		sx: scale,
		sy: scale,
		zoomShift: Math.log2(scale)
	};
	writeFileSync(outFile, JSON.stringify(params, null, 2) + '\n');
	const halfH = ((bbox[3] - bbox[1]) / 2) * scale;
	console.log(
		`world params: scaled ${scale.toFixed(0)}x, zoom shift ${params.zoomShift.toFixed(2)}, ` +
			`city spans lat -${toLat(halfH).toFixed(1)}..${toLat(halfH).toFixed(1)} (poles blank)`
	);
} else if (mode === 'warp') {
	const [paramsFile, inFile, outFile] = args;
	const { bearing, center, bbox, scale, zoomShift } = JSON.parse(readFileSync(paramsFile, 'utf8'));
	const theta = (bearing * Math.PI) / 180;
	const cos = Math.cos(theta);
	const sin = Math.sin(theta);
	const [cx, cy] = center;
	const [bx0, by0, bx1, by1] = bbox;
	// Middle of the rotated extent: maps to lon 0, lat 0
	const mx = (bx0 + bx1) / 2;
	const my = (by0 + by1) / 2;
	const shift = Math.floor(zoomShift);

	const fc = JSON.parse(readFileSync(inFile, 'utf8'));
	for (const f of fc.features) {
		eachPosition(f.geometry, (p) => {
			const dx = toX(p[0]) - cx;
			const dy = toY(p[1]) - cy;
			const rx = dx * cos - dy * sin;
			const ry = dx * sin + dy * cos;
			const X = (rx - mx) * scale;
			const Y = (ry - my) * scale;
			p[0] = +toLon(X).toFixed(7);
			p[1] = +toLat(Y).toFixed(7);
		});
		if (f.tippecanoe) {
			for (const k of ['minzoom', 'maxzoom']) {
				if (f.tippecanoe[k] !== undefined) f.tippecanoe[k] = Math.max(0, f.tippecanoe[k] - shift);
			}
		}
	}
	writeFileSync(outFile, JSON.stringify(fc));
} else {
	console.error('usage: world_warp.mjs params <city.geojson> <bearing_deg> <params.json>');
	console.error('       world_warp.mjs warp <params.json> <in.geojson> <out.geojson>');
	process.exit(1);
}
