import type { StyleSpecification } from 'maplibre-gl'

export type BaseLayer = 'topo' | 'os-outdoor' | 'satellite'

export const DEFAULT_BASE_LAYER: BaseLayer = 'topo'

interface RasterLayer {
  label: string
  tiles: string[]
  minzoom?: number
  maxzoom: number
  attribution: string
}

export const BASE_LAYERS: Record<BaseLayer, RasterLayer> = {
  // Default: worldwide, and needs no API key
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

// Transparent overlay of ski runs and lifts, drawn over any base layer.
// Their terms: no bulk downloads, and run your own cache above 50,000 tiles a day.
const PISTES: RasterLayer = {
  label: 'Pistes',
  tiles: ['https://tiles.opensnowmap.org/pistes/{z}/{x}/{y}.png'],
  minzoom: 9,
  maxzoom: 18,
  attribution:
    'Pistes © <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>, ' +
    ' <a href="https://www.opensnowmap.org">OpenSnowMap</a> (CC-BY-SA)',
}

export const PISTE_LAYER_ID = 'pistes'

export const baseLayerId = (id: BaseLayer) => `base-${id}`

/**
 * One style holding every base layer plus the piste overlay. Switching layers
 * only changes visibility, so tracks, fences and markers stay in place.
 * MapLibre doesn't request tiles for hidden layers.
 */
export function buildStyle(
  base: BaseLayer = DEFAULT_BASE_LAYER,
  showPistes = true,
): StyleSpecification {
  const style: StyleSpecification = { version: 8, sources: {}, layers: [] }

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
    })
  }

  for (const id of Object.keys(BASE_LAYERS) as BaseLayer[]) {
    add(baseLayerId(id), BASE_LAYERS[id], id === base)
  }
  add(PISTE_LAYER_ID, PISTES, showPistes)

  return style
}
