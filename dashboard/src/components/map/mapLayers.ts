import type { Map as MapLibreMap, RasterDEMSourceSpecification, StyleSpecification } from 'maplibre-gl'

export type BaseLayer = 'topo' | 'osm' | 'ign' | 'os-outdoor' | 'satellite'
export type Overlay = 'slopes' | 'routes' | 'pistes'

/**
 * The base layer for the place the map is looking at, until someone picks one:
 * OpenStreetMap in a rough box around the UK and Ireland, OpenTopoMap elsewhere.
 * The iPhone app has the same rule (ios/SkiTAK/Map/MapLayers.swift).
 */
export const defaultBaseLayer = ({ lat, lng }: { lat: number; lng: number }): BaseLayer =>
  lat > 49.8 && lat < 61 && lng > -11 && lng < 1.8 ? 'osm' : 'topo'

interface RasterLayer {
  label: string
  tiles: string[]
  title?: string
  minzoom?: number
  maxzoom: number
  attribution: string
  opacity?: number
}

// Free, keyless layers from IGN, France's mapping agency.
// Outside France most tiles are 404, which MapLibre leaves blank.
const ignTiles = (layer: string) => [
  'https://data.geopf.fr/wmts?SERVICE=WMTS&REQUEST=GetTile&VERSION=1.0.0' +
    `&LAYER=${layer}&STYLE=normal&FORMAT=image/png` +
    '&TILEMATRIXSET=PM&TILEMATRIX={z}&TILECOL={x}&TILEROW={y}',
]
const IGN_ATTRIBUTION = '© <a href="https://cartes.gouv.fr">IGN</a>'

export const BASE_LAYERS: Record<BaseLayer, RasterLayer> = {
  // Worldwide, and needs no API key
  'topo': {
    label: 'OpenTopo',
    tiles: [
      'https://a.tile.opentopomap.org/{z}/{x}/{y}.png',
      'https://b.tile.opentopomap.org/{z}/{x}/{y}.png',
      'https://c.tile.opentopomap.org/{z}/{x}/{y}.png',
    ],
    maxzoom: 17,
    attribution:
      '© <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors, SRTM, ' +
      '<a href="https://opentopomap.org">OpenTopoMap</a> (CC-BY-SA)',
  },
  // Their terms (operations.osmfoundation.org/policies/tiles): this exact address,
  // the credit always in view, and no bulk or offline downloads
  'osm': {
    label: 'OpenStreetMap',
    tiles: ['https://tile.openstreetmap.org/{z}/{x}/{y}.png'],
    maxzoom: 19,
    attribution: '© <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors',
  },
  'ign': {
    label: 'IGN France',
    tiles: ignTiles('GEOGRAPHICALGRIDSYSTEMS.PLANIGNV2'),
    maxzoom: 19,
    attribution: IGN_ATTRIBUTION,
  },
  'os-outdoor': {
    label: 'OS Outdoor',
    // Great Britain only. Proxied through our Nginx — key never reaches the
    // browser. Blank unless the server has a valid OS_MAPS_API_KEY.
    tiles: ['/os-tiles/{z}/{x}/{y}.png'],
    maxzoom: 20,
    attribution: '© Crown copyright and database rights OS',
  },
  'satellite': {
    label: 'Satellite',
    tiles: ['https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}'],
    maxzoom: 19,
    attribution: '© Esri, Maxar, Earthstar Geographics',
  },
}

// Transparent layers drawn over any base layer, bottom to top
export const OVERLAYS: Record<Overlay, RasterLayer> = {
  'slopes': {
    label: 'Slope angle',
    title: 'Shade slopes steeper than 30° (France only)',
    tiles: ignTiles('GEOGRAPHICALGRIDSYSTEMS.SLOPES.MOUNTAIN'),
    maxzoom: 16,
    attribution: IGN_ATTRIBUTION,
    opacity: 0.5,
  },
  'routes': {
    label: 'Ski touring',
    title: 'Show ski touring and snowshoe routes (France only)',
    tiles: ignTiles('TRACES.RANDO.HIVERNALE'),
    minzoom: 6,
    maxzoom: 16,
    attribution: IGN_ATTRIBUTION,
  },
  // Their terms: no bulk downloads, and run your own cache above 50,000 tiles a day
  'pistes': {
    label: 'Pistes',
    title: 'Show ski runs and lifts (zoom in to see them)',
    tiles: ['https://tiles.opensnowmap.org/pistes/{z}/{x}/{y}.png'],
    minzoom: 9,
    maxzoom: 18,
    attribution:
      'Pistes © <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>, ' +
      '<a href="https://www.opensnowmap.org">OpenSnowMap</a> (CC-BY-SA)',
  },
}

export const DEFAULT_OVERLAYS: Record<Overlay, boolean> = {
  slopes: false,
  routes: false,
  pistes: true,
}

// Colours of IGN's slope-angle tiles
export const SLOPE_LEGEND = [
  { label: '30–35°', color: '#f1e70b' },
  { label: '35–40°', color: '#f86f21' },
  { label: '40–45°', color: '#f80000' },
  { label: 'over 45°', color: '#cb87ba' },
]

// Heights, for the 3D view: made by ios/tools/map-heights.py, which says whose
// they are. The ground is flat where there are none.
const HEIGHTS: RasterDEMSourceSpecification = {
  type: 'raster-dem',
  tiles: [`${location.origin}/heights/{z}/{x}/{y}.webp`],
  encoding: 'terrarium',
  tileSize: 256,
  minzoom: 8,
  maxzoom: 13,
  bounds: [-8.7, 44.7, 7.35, 60.9],
  attribution:
    'Heights © IGN, © Regione Piemonte (CC BY 4.0), © DLR/Airbus, Copernicus (<a href="/heights/credits.txt" target="_blank">full credits</a>)',
}
export const GROUND = 'ground'
export const RELIEF = 'relief'

/**
 * OpenTopoMap's further-out pictures are deep red-brown, which on raised ground
 * looks like steep slopes. OpenStreetMap's are pale. The iPhone app does the
 * same (ios/SkiTAK/Resources/map3d/map3d.js).
 */
export const withoutRedBrown = (url: string) =>
  url.replace(/^https:\/\/[abc]\.tile\.opentopomap\.org\/(?=(\d|10)\/)/, 'https://tile.openstreetmap.org/')

export const baseLayerId = (id: BaseLayer) => `base-${id}`
export const overlayLayerId = (id: Overlay) => `overlay-${id}`

export function setLayerVisible(map: MapLibreMap, id: string, visible: boolean) {
  if (map.getLayer(id)) map.setLayoutProperty(id, 'visibility', visible ? 'visible' : 'none')
}

export function showBaseLayer(map: MapLibreMap, base: BaseLayer) {
  for (const id of Object.keys(BASE_LAYERS) as BaseLayer[]) {
    setLayerVisible(map, baseLayerId(id), id === base)
  }
}

/**
 * One style holding every base layer and overlay. Switching layers
 * only changes visibility, so tracks, fences and markers stay in place.
 * MapLibre doesn't request tiles for hidden layers.
 */
export function buildStyle(
  base: BaseLayer,
  overlays: Record<Overlay, boolean> = DEFAULT_OVERLAYS,
): StyleSpecification {
  const style: StyleSpecification = {
    version: 8,
    // MapLibre asks for the ground and the shading to have a source each
    sources: { [GROUND]: HEIGHTS, [RELIEF]: HEIGHTS },
    layers: [],
    sky: { 'sky-color': '#7db4e8', 'horizon-color': '#dfeefa', 'sky-horizon-blend': 0.6 },
  }

  const add = (id: string, layer: RasterLayer, visible: boolean) => {
    style.sources[id] = {
      type: 'raster',
      tiles: layer.tiles,
      tileSize: 256,
      minzoom: layer.minzoom ?? 0,
      maxzoom: layer.maxzoom,
      attribution: layer.attribution,
    }
    style.layers.push({
      id,
      type: 'raster',
      source: id,
      layout: { visibility: visible ? 'visible' : 'none' },
      paint: { 'raster-opacity': layer.opacity ?? 1 },
    })
  }

  for (const id of Object.keys(BASE_LAYERS) as BaseLayer[]) {
    add(baseLayerId(id), BASE_LAYERS[id], id === base)
  }
  style.layers.push({
    id: RELIEF,
    type: 'hillshade',
    source: RELIEF,
    layout: { visibility: 'none' },
    paint: { 'hillshade-exaggeration': 0.35 },
  })
  for (const id of Object.keys(OVERLAYS) as Overlay[]) {
    add(overlayLayerId(id), OVERLAYS[id], overlays[id])
  }

  return style
}
