// The 3D view's page. Map3DView.swift starts it, tells it what to show, and is
// told about taps. Names never come here as text to lay out: markers are pictures.
'use strict'

const MARKER_DOT = 14 // px from the top of a marker's picture to the spot it marks
const markers = new Map()
let map

const tell = (message) => webkit.messageHandlers.map.postMessage(message)

// OpenTopoMap's further-out pictures are deep red-brown, which on raised ground
// looks like steep slopes. OpenStreetMap's are pale. The website does the same
// (dashboard/src/components/map/mapLayers.ts)
const withoutRedBrown = (url) =>
  url.replace(/^https:\/\/[abc]\.tile\.opentopomap\.org\/(?=(\d|10)\/)/, 'https://tile.openstreetmap.org/')

function start(style, center, zoom) {
  const heights = {
    type: 'raster-dem', tiles: [`${location.origin}/heights/{z}/{x}/{y}.webp`], encoding: 'terrarium',
    tileSize: 256, minzoom: 8, maxzoom: 13, bounds: [-8.7, 44.7, 7.35, 60.9],
    attribution: 'Heights © IGN, © Regione Piemonte (CC BY 4.0), '
      + '<a href="https://github.com/tilezen/joerd/blob/master/docs/attribution.md">others</a>; UK heights '
      // The wording their licence asks for
      + 'produced using Copernicus WorldDEM-30 © DLR e.V. 2010-2014 and © Airbus Defence and Space GmbH 2014-2018 '
      + 'provided under COPERNICUS by the European Union and ESA; all rights reserved',
  }
  // MapLibre asks for the ground and the shading to have a source each
  Object.assign(style.sources, { ground: heights, relief: heights })
  style.terrain = { source: 'ground' }
  style.sky = { 'sky-color': '#7db4e8', 'horizon-color': '#dfeefa', 'sky-horizon-blend': 0.6 }
  const firstOverlay = style.layers.findIndex((layer) => layer.id === 'slopes')
  style.layers.splice(firstOverlay, 0, {
    id: 'relief', type: 'hillshade', source: 'relief', paint: { 'hillshade-exaggeration': 0.35 },
  })

  map = new maplibregl.Map({
    container: 'map', style, center, zoom, pitch: 60, maxPitch: 70, maxZoom: 18, attributionControl: false,
    pixelRatio: Math.min(devicePixelRatio, 2), // sharper than this costs battery
    transformRequest: (url) => ({ url: withoutRedBrown(url) }),
  })
  map.addControl(new maplibregl.AttributionControl({ compact: true }), 'top-left')
  map.addControl(new maplibregl.NavigationControl({ showZoom: false, visualizePitch: true }), 'top-left')
  map.on('moveend', () => {
    const { lat, lng } = map.getCenter()
    tell({ kind: 'moved', lat, lon: lng, zoom: map.getZoom() })
  })
  map.on('click', (event) => {
    let nearest, distance = 32
    for (const [id, { marker, canTap }] of markers) {
      const box = marker.getElement().getBoundingClientRect()
      const away = Math.hypot(box.x + box.width / 2 - event.point.x, box.y + MARKER_DOT - event.point.y)
      if (canTap && away < distance) [nearest, distance] = [id, away]
    }
    if (nearest) return tell({ kind: 'marker', id: nearest })
    const { x, y } = event.point
    const [line] = map.queryRenderedFeatures([[x - 12, y - 12], [x + 12, y + 12]], { layers: ['lines'] })
    tell({ kind: 'point', lat: event.lngLat.lat, lon: event.lngLat.lng, line: line?.properties.id ?? null })
  })
  // If the last tile to answer is a missing one (404), MapLibre isn't loaded until it draws again
  const redraw = setInterval(() => map.triggerRepaint(), 500)
  return new Promise((resolve) => map.once('load', () => {
    clearInterval(redraw)
    // Credits start folded behind their (i), as on the flat map
    const credits = document.querySelector('.maplibregl-ctrl-attrib')
    credits.removeAttribute('open')
    credits.classList.remove('maplibregl-compact-show')
    // And use one zoom for the whole view, not further-out pictures in the distance
    map.setSourceTileLodParams(1, 3, 'topo')
    resolve(true)
  }))
}

/** lines is null if they haven't changed */
function show(visible, wanted, lines) {
  if (lines) map.getSource('lines').setData(lines)
  for (const { id, source } of map.getStyle().layers) {
    if (source === 'lines') continue
    // Shading would change the slope-angle colours
    const isVisible = id === 'relief' ? !visible.includes('slopes') : visible.includes(id)
    const value = isVisible ? 'visible' : 'none'
    if (map.getLayoutProperty(id, 'visibility') !== value) map.setLayoutProperty(id, 'visibility', value)
  }
  const ids = new Set(wanted.map(({ id }) => id))
  for (const [id, { marker }] of markers) {
    if (!ids.has(id)) { marker.remove(); markers.delete(id) }
  }
  for (const { id, lat, lon, label, picture, opacity, behindHill, canTap } of wanted) {
    let marker = markers.get(id)?.marker
    if (!marker) {
      const element = new Image()
      element.className = 'marker'
      // For VoiceOver. Otherwise MapLibre calls them all "Map marker", and buttons
      element.ariaLabel = label
      element.role = canTap ? 'button' : 'img'
      marker = new maplibregl.Marker({ element, anchor: 'top', offset: [0, -MARKER_DOT] }).setLngLat([lon, lat]).addTo(map)
    }
    const element = marker.getElement()
    if (element.src !== picture) element.src = picture
    element.ariaLabel = label
    marker.setLngLat([lon, lat]).setOpacity(opacity, behindHill)
    markers.set(id, { marker, canTap })
  }
}

function go(points) {
  if (points.length === 1) {
    map.easeTo({ center: points[0], zoom: Math.max(map.getZoom(), 14) })
    return
  }
  const margin = 0.002 // don't zoom right in on people standing together
  const lons = points.map(([lon]) => lon), lats = points.map(([, lat]) => lat)
  map.fitBounds(
    [[Math.min(...lons) - margin, Math.min(...lats) - margin], [Math.max(...lons) + margin, Math.max(...lats) + margin]],
    { padding: { top: 130, left: 50, bottom: 180, right: 70 }, bearing: map.getBearing(), pitch: map.getPitch() },
  )
}
