# Style examples

MapLibre GL style.json files for the tilesets this pipeline builds. They are the styles used on
[williambdavis.ca/projects/torontodata](https://williambdavis.ca/projects/torontodata/).

| Style | Tileset(s) | |
|---|---|---|
| `base.json` | `base.pmtiles` | full-detail reference map |
| `base-light.json` | `base-light.pmtiles` | greyscale, light |
| `base-dark.json` | `base-light.pmtiles` | greyscale, dark |
| `satellite.json` | `ortho.pmtiles` + `base-light.pmtiles` | aerial imagery with roads and labels (`make ortho`) |
| `globe.json` | `world.pmtiles` | the city warped onto a globe (`make world`); use MapLibre's globe projection |

Each style points at its tileset with a relative `pmtiles://<name>.pmtiles` URL, so the
`.pmtiles` files go next to the page that loads the style. To load them from a host instead, change
the source `url` to `pmtiles://https://your-host/<name>.pmtiles` (the host must support HTTP range
requests and CORS).

```html
<link rel="stylesheet" href="https://unpkg.com/maplibre-gl@5.24.1/dist/maplibre-gl.css">
<script src="https://unpkg.com/maplibre-gl@5.24.1/dist/maplibre-gl.js"></script>
<script src="https://unpkg.com/pmtiles@4.5.0/dist/pmtiles.js"></script>
<div id="map" style="height: 100vh"></div>
<script>
  const protocol = new pmtiles.Protocol();
  maplibregl.addProtocol('pmtiles', protocol.tile);
  new maplibregl.Map({ container: 'map', style: 'base.json', center: [-79.3786, 43.6432], zoom: 12, bearing: -16.5 });
</script>
```

Serve the folder with a server that supports range requests (`npx http-server`; `python -m http.server`
does not). Labels use the browser's system fonts, so the styles need no glyph or sprite server
(MapLibre 5.11+).

The styles are written for the Toronto schema. When adapting the pipeline for another city, keep the
same layer names and attributes and they work unchanged.
