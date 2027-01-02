import { useEffect, useRef, useState } from 'react'
import maplibregl from 'maplibre-gl'
import 'maplibre-gl/dist/maplibre-gl.css'
import { useStore } from '@/store'
import { TEAM_COLORS } from '@/types'
import { escapeHtml } from '@/lib/html'
import { sharedApi, type SharedItem } from '@/api/shared'
import { useShared, useSharedChange } from '@/hooks/useShared'
import { useRoutes } from '@/hooks/useRoutes'
import { routeColor, type Line } from '@/lib/routes'
import clsx from 'clsx'
import {
  BASE_LAYERS,
  DEFAULT_OVERLAYS,
  GROUND,
  OVERLAYS,
  RELIEF,
  SLOPE_LEGEND,
  baseLayerId,
  buildStyle,
  defaultBaseLayer,
  overlayLayerId,
  setLayerVisible,
  showBaseLayer,
  withoutRedBrown,
  type BaseLayer,
  type Overlay,
} from './mapLayers'

const UK = { lat: 54, lng: -2 }
// Markers must still be easy to see when a mountain is in the way
const BEHIND_A_HILL = '0.6'

export function LiveMap() {
  const mapContainer = useRef<HTMLDivElement>(null)
  const map = useRef<maplibregl.Map | null>(null)
  const markers = useRef<Record<string, maplibregl.Marker>>({})
  const [localLayer, setLocalLayer] = useState(defaultBaseLayer(UK)) // follows the map
  const [pickedLayer, setPickedLayer] = useState<BaseLayer>()
  const activeLayer = pickedLayer ?? localLayer
  const [overlays, setOverlays] = useState(DEFAULT_OVERLAYS)
  const isInUK = localLayer === 'osm' // roughly; there are no slope colours there
  const showsSlopes = overlays.slopes && !isInUK
  const [is3D, setIs3D] = useState(false)
  const is3DRef = useRef(is3D)
  is3DRef.current = is3D
  const [showLayers, setShowLayers] = useState(false) // phones only; larger screens always show them

  const clients = useStore((s) => s.clients)
  const selectedUid = useStore((s) => s.selectedUid)
  const selectClient = useStore((s) => s.selectClient)
  const { routes } = useRoutes().data ?? {}
  const shownRoutes = useStore((s) => s.shownRoutes)
  const routeDraft = useStore((s) => s.routeDraft)
  const lookingAt = useStore((s) => s.lookingAt)
  const lines = [
    ...(routes ?? []).filter((r) => shownRoutes.includes(r.id) && r.id !== routeDraft?.id),
    ...(routeDraft ? [routeDraft] : []),
  ]
  const linesRef = useRef(lines)
  linesRef.current = lines
  const geofences = useStore((s) => s.geofences)
  const fencesRef = useRef(geofences)
  fencesRef.current = geofences
  const newPoint = useStore((s) => s.newPoint)
  const { items: shared, sos } = useShared().data ?? {}
  const { mutate: removePoint } = useSharedChange(sharedApi.removePoint)
  const drawingFence = useStore((s) => s.drawingFence)
  const drawingRef = useRef(drawingFence)
  drawingRef.current = drawingFence

  // ── Initialise map ───────────────────────────────────────────────────────
  useEffect(() => {
    if (!mapContainer.current || map.current) return

    map.current = new maplibregl.Map({
      container: mapContainer.current,
      style: buildStyle(activeLayer, overlays),
      center: UK,
      zoom: 6,
      transformRequest: (url) => ({ url: is3DRef.current ? withoutRedBrown(url) : url }),
      attributionControl: { compact: false }, // OpenStreetMap's credit must stay in view
    })

    map.current.addControl(new maplibregl.NavigationControl(), 'top-right')
    map.current.addControl(
      new maplibregl.GeolocateControl({ trackUserLocation: false }),
      'top-right',
    )
    map.current.addControl(new maplibregl.ScaleControl({ unit: 'metric' }), 'bottom-right')

    map.current.on('move', () => setLocalLayer(defaultBaseLayer(map.current!.getCenter())))

    // Sources can only be added once the style has loaded, so sync the
    // overlays whenever it loads or changes.
    const syncAll = () => {
      syncRoutes(map.current!, linesRef.current)
      syncFences(map.current!, fencesRef.current, drawingRef.current)
    }
    map.current.on('load', syncAll)
    // One zoom for the whole view, not further-out pictures in the distance
    map.current.on('load', (e) => e.target.setSourceTileLodParams(1, 3, baseLayerId('topo')))
    map.current.on('styledata', syncAll)

    // Click-to-draw: while drawing, clicks add polygon vertices
    map.current.on('click', (e) => {
      const { drawingFence, addDrawingPoint, newPoint, setNewPoint, routeDraft, moveRoutePoint } = useStore.getState()
      const place = { lat: e.lngLat.lat, lon: e.lngLat.lng }
      if (drawingFence !== null) addDrawingPoint(place)
      else if (newPoint) setNewPoint(place)
      else if (routeDraft?.isDrawing && e.originalEvent.target === e.target.getCanvas()) moveRoutePoint(null, place)
    })

    return () => {
      map.current?.remove()
      map.current = null
    }
  }, [])

  // ── Routes, and the points of one being drawn ────────────────────────────
  useEffect(() => {
    if (map.current) syncRoutes(map.current, linesRef.current)
  }, [routes, shownRoutes, routeDraft])

  useEffect(() => {
    const m = map.current
    if (!m || !routeDraft?.isDrawing) return
    const handles = routeDraft.points.map(([lat, lon], i) => {
      const element = document.createElement('div')
      element.className = 'w-4 h-4 rounded-full bg-white border-4 cursor-move shadow'
      element.style.borderColor = i ? routeColor(routeDraft.id) : '#22c55e'
      const handle = new maplibregl.Marker({ element, draggable: true }).setLngLat([lon, lat]).addTo(m)
      handle.on('dragend', () => {
        const { lat, lng } = handle.getLngLat()
        useStore.getState().moveRoutePoint(i, { lat, lon: lng })
      })
      return handle
    })
    return () => handles.forEach((handle) => handle.remove())
  }, [routeDraft])

  useEffect(() => {
    if (!map.current || !lookingAt?.length) return
    const bounds = new maplibregl.LngLatBounds()
    lookingAt.forEach(([lat, lon]) => bounds.extend([lon, lat]))
    map.current.fitBounds(bounds, { padding: 60, maxZoom: 16 })
  }, [lookingAt])

  // ── Geofence overlays + drawing preview ──────────────────────────────────
  useEffect(() => {
    if (map.current?.isStyleLoaded()) syncFences(map.current, geofences, drawingFence)
    const canvas = map.current?.getCanvas()
    if (canvas) canvas.style.cursor = drawingFence !== null || newPoint || routeDraft?.isDrawing ? 'crosshair' : ''
  }, [geofences, drawingFence, newPoint, routeDraft?.isDrawing])

  // ── Switch base layer / overlays ─────────────────────────────────────────
  useEffect(() => {
    const m = map.current
    if (!m) return
    showBaseLayer(m, activeLayer)
    for (const id of Object.keys(OVERLAYS) as Overlay[]) {
      setLayerVisible(m, overlayLayerId(id), id === 'slopes' ? showsSlopes : overlays[id])
    }
    // Not with slope angles: shading would change their colours
    setLayerVisible(m, RELIEF, is3D && !showsSlopes)
  }, [activeLayer, overlays, showsSlopes, is3D])

  // ── 3D ground ────────────────────────────────────────────────────────────
  useEffect(() => {
    const m = map.current
    if (!m || (!is3D && !m.getTerrain())) return
    m.setTerrain(is3D ? { source: GROUND } : null)
    m.refreshTiles(baseLayerId('topo')) // some now come from elsewhere
    const tilt = () => m.easeTo({ pitch: is3D ? 60 : 0 })
    if (!is3D) return void tilt()
    // Once the heights are here; before that, the view would be from inside the mountain
    m.once('idle', tilt)
    // If the last tile to answer is a missing one (404), MapLibre isn't idle until it draws again
    const redraw = setInterval(() => m.triggerRepaint(), 500)
    m.once('idle', () => clearInterval(redraw))
    return () => {
      clearInterval(redraw)
      m.off('idle', tilt)
    }
  }, [is3D])

  // ── Update client markers ────────────────────────────────────────────────
  useEffect(() => {
    if (!map.current) return

    const activeUids = new Set(Object.keys(clients))

    Object.keys(markers.current).forEach((uid) => {
      if (!activeUids.has(uid)) {
        markers.current[uid].remove()
        delete markers.current[uid]
      }
    })

    Object.values(clients).forEach((client) => {
      if (!client.position) return
      const { lat, lon } = client.position
      const color = TEAM_COLORS[client.teamColor]
      const isSelected = client.uid === selectedUid
      const isOffline = !client.isOnline

      if (markers.current[client.uid]) {
        markers.current[client.uid].setLngLat([lon, lat])
        updateMarkerElement(markers.current[client.uid], color, isSelected, isOffline)
      } else {
        const el = createMarkerElement(client.callsign, color, isSelected, isOffline)
        el.addEventListener('click', () => selectClient(client.uid))

        markers.current[client.uid] = new maplibregl.Marker({ element: el, anchor: 'bottom', opacityWhenCovered: BEHIND_A_HILL })
          .setLngLat([lon, lat])
          .setPopup(
            new maplibregl.Popup({ offset: 25 }).setHTML(`
              <div class="font-medium text-sm">${escapeHtml(client.callsign)}</div>
              ${client.speedMs != null ? `<div class="text-xs text-gray-400">${(client.speedMs * 3.6).toFixed(1)} km/h</div>` : ''}
              ${client.batteryPct != null ? `<div class="text-xs">🔋 ${client.batteryPct}%</div>` : ''}
              ${client.heartRateBpm != null ? `<div class="text-xs">♥ ${client.heartRateBpm} bpm</div>` : ''}
            `),
          )
          .addTo(map.current!)
      }
    })
  }, [clients, selectedUid])

  // ── SOS markers ──────────────────────────────────────────────────────────
  useEffect(() => {
    const m = map.current
    if (!m) return
    const markers = (sos ?? []).flatMap(({ name, lat, lon }) => {
      if (lat == null || lon == null) return []
      const el = document.createElement('div')
      el.className = 'flex items-center justify-center w-8 h-8 rounded-full text-lg shadow-lg cursor-pointer'
      el.style.backgroundColor = '#ef4444'
      el.textContent = '🆘'
      el.title = `SOS from ${name}`
      return new maplibregl.Marker({ element: el, opacityWhenCovered: '1' })
        .setLngLat([lon, lat])
        .setPopup(new maplibregl.Popup().setText(`SOS from ${name}`))
        .addTo(m)
    })
    return () => markers.forEach((marker) => marker.remove())
  }, [sos])

  // ── Shared points, and the one being added ───────────────────────────────
  useEffect(() => {
    const m = map.current
    if (!m) return
    const pins = (shared ?? []).flatMap((item) => {
      if (item.kind !== 'point' || item.lat == null || item.lon == null) return []
      const popup = document.createElement('div')
      const line = (text: string, className: string) => {
        popup.appendChild(Object.assign(document.createElement('div'), { textContent: text, className }))
      }
      line(item.text, 'font-medium text-sm')
      line(`From ${item.sender}${item.to.length ? ` to ${item.to.join(', ')}` : ''}`, 'text-xs text-gray-400')
      const remove = document.createElement('button')
      remove.textContent = 'Remove for everyone'
      remove.className = 'mt-2 text-xs text-accent-red'
      remove.addEventListener('click', () => removePoint(item.uid))
      popup.appendChild(remove)
      return new maplibregl.Marker({ element: createPinElement(item), anchor: 'top' })
        .setLngLat([item.lon, item.lat])
        .setOffset([0, -14])
        .setPopup(new maplibregl.Popup({ offset: 18 }).setDOMContent(popup))
        .addTo(m)
    })
    pins.forEach((pin) => pin.setOpacity('1', BEHIND_A_HILL))
    return () => pins.forEach((pin) => pin.remove())
  }, [shared])

  useEffect(() => {
    if (!map.current || !newPoint || newPoint === 'choosing') return
    const pin = new maplibregl.Marker({ color: '#f59e0b' })
      .setLngLat([newPoint.lon, newPoint.lat])
      .addTo(map.current)
    return () => void pin.remove()
  }, [newPoint])

  // ── Auto-fit bounds to connected clients ─────────────────────────────────
  useEffect(() => {
    if (!map.current) return
    const positioned = Object.values(clients).filter((c) => c.position)
    if (positioned.length === 0) return

    if (positioned.length === 1) {
      const { lat, lon } = positioned[0].position!
      map.current.flyTo({ center: [lon, lat], zoom: 14 })
      return
    }

    const lons = positioned.map((c) => c.position!.lon)
    const lats = positioned.map((c) => c.position!.lat)
    map.current.fitBounds(
      [[Math.min(...lons), Math.min(...lats)], [Math.max(...lons), Math.max(...lats)]],
      { padding: 80, maxZoom: 16 },
    )
  }, [Object.keys(clients).length])

  const onlineCount = Object.values(clients).filter((c) => c.isOnline).length

  return (
    <div className="relative w-full h-full">
      <div ref={mapContainer} className="w-full h-full" />

      {/* Online count */}
      <div className="absolute top-3 left-3 bg-surface-raised/90 backdrop-blur rounded-lg px-3 py-1.5 text-sm font-medium border border-surface-border pointer-events-none">
        <span className="text-accent-green">{onlineCount}</span>
        <span className="text-gray-400">/{Object.keys(clients).length} online</span>
      </div>

      {/* Layer switchers — behind a button on a phone; otherwise clear of a two-line attribution */}
      <div className="absolute z-10 top-14 sm:top-auto sm:bottom-16 left-3 right-16 sm:right-auto flex flex-col items-start gap-1 pointer-events-none">
        <div className={layerRow}>
          <LayerButton
            label="3D"
            title="Raise the hills and mountains, in the UK and around Tignes and the Milky Way. Drag with the right button, or two fingers, to look around"
            active={is3D}
            onClick={() => setIs3D(!is3D)}
          />
        </div>
        <button
          onClick={() => setShowLayers(!showLayers)}
          aria-expanded={showLayers}
          className="sm:hidden pointer-events-auto bg-surface-raised/90 backdrop-blur rounded-lg px-3 text-sm font-medium border border-surface-border"
        >
          Layers {showLayers ? '▴' : '▾'}
        </button>
        {overlays.slopes && isInUK && (
          <div className="bg-orange-400 text-black font-semibold rounded-lg px-2.5 py-1.5 text-xs">
            No slope colours in the UK. The ground may still be steep.
          </div>
        )}
        {showsSlopes && (
          <div className="flex flex-wrap gap-x-2 bg-surface-raised/90 backdrop-blur rounded-lg px-2.5 py-1.5 text-xs border border-surface-border">
            {SLOPE_LEGEND.map(({ label, color }) => (
              <span key={label} className="flex items-center gap-1">
                <span className="w-3 h-3 rounded-sm" style={{ background: color }} />
                {label}
              </span>
            ))}
          </div>
        )}
        <div className={clsx(layerRow, !showLayers && 'max-sm:hidden')}>
          {(Object.keys(OVERLAYS) as Overlay[]).map((key) => (
            <LayerButton
              key={key}
              label={OVERLAYS[key].label}
              title={OVERLAYS[key].title}
              active={overlays[key]}
              onClick={() => setOverlays((o) => ({ ...o, [key]: !o[key] }))}
            />
          ))}
        </div>
        <div className={clsx(layerRow, !showLayers && 'max-sm:hidden')}>
          {(Object.keys(BASE_LAYERS) as BaseLayer[]).map((key) => (
            <LayerButton
              key={key}
              label={BASE_LAYERS[key].label}
              active={activeLayer === key}
              onClick={() => setPickedLayer(key)}
            />
          ))}
        </div>
      </div>
    </div>
  )
}

const layerRow =
  'flex flex-wrap gap-1 pointer-events-auto bg-surface-raised/90 backdrop-blur rounded-lg p-1 border border-surface-border'

function LayerButton({ label, title, active, onClick }: {
  label: string
  title?: string
  active: boolean
  onClick: () => void
}) {
  return (
    <button
      onClick={onClick}
      title={title}
      aria-pressed={active}
      className={clsx(
        'px-2.5 py-1 rounded-md text-xs font-medium transition-colors',
        active ? 'bg-accent text-white' : 'text-gray-400 hover:text-white',
      )}
    >
      {label}
    </button>
  )
}

// ── Helpers ───────────────────────────────────────────────────────────────

function createMarkerElement(callsign: string, color: string, selected: boolean, offline: boolean) {
  const el = document.createElement('div')
  el.className = 'flex flex-col items-center cursor-pointer group'
  el.innerHTML = `
    <div style="background:${offline ? '#6b7280' : color};border:${selected ? '3px solid white' : '2px solid rgba(0,0,0,0.4)'}"
         class="w-10 h-10 rounded-full flex items-center justify-center shadow-lg text-white text-xs font-bold uppercase transition-transform group-hover:scale-110">
      ${escapeHtml(callsign.slice(0, 2))}
    </div>
    <div class="mt-0.5 px-1.5 py-0.5 rounded text-xs font-medium text-white shadow"
         style="background:rgba(0,0,0,0.65)">
      ${escapeHtml(callsign)}
    </div>
  `
  return el
}

/** A diamond, so that it isn't taken for a person */
function createPinElement({ text, icon, color = '' }: SharedItem) {
  const el = document.createElement('div')
  el.className = 'flex flex-col items-center cursor-pointer'
  const spot = `border:3px solid ${color};background:radial-gradient(${color} 45%, white 50%)`
  el.innerHTML = `
    ${
      icon
        ? `<img src="${escapeHtml(sharedApi.iconUrl(icon))}" alt="" class="w-7 h-7 drop-shadow">`
        : `<div class="w-5 h-5 my-1 rounded-full shadow-lg" style="${escapeHtml(spot)}"></div>`
    }
    <div class="px-1.5 py-0.5 rounded text-xs font-medium text-white" style="background:rgba(0,0,0,0.65)">
      ${escapeHtml(text)}
    </div>
  `
  return el
}

function updateMarkerElement(marker: maplibregl.Marker, color: string, selected: boolean, offline: boolean) {
  const circle = marker.getElement().querySelector('div') as HTMLElement | null
  if (!circle) return
  circle.style.background = offline ? '#6b7280' : color
  circle.style.border = selected ? '3px solid white' : '2px solid rgba(0,0,0,0.4)'
}

// Draw routes on the current style, with a dot where each starts.
// Safe to call repeatedly (idempotent per style).
function syncRoutes(m: maplibregl.Map, routes: Array<{ id: string; points: Line }>) {
  const SOURCE = 'skitak-routes'
  const data: GeoJSON.FeatureCollection = {
    type: 'FeatureCollection',
    features: routes.filter((r) => r.points.length > 1).flatMap(({ id, points }) => {
      const coordinates = points.map(([lat, lon]) => [lon, lat])
      const properties = { color: routeColor(id) }
      return [
        { type: 'Feature', properties, geometry: { type: 'LineString', coordinates } },
        { type: 'Feature', properties, geometry: { type: 'Point', coordinates: coordinates[0] } },
      ] as GeoJSON.Feature[]
    }),
  }
  try {
    const existing = m.getSource(SOURCE) as maplibregl.GeoJSONSource | undefined
    if (existing) return void existing.setData(data)
    m.addSource(SOURCE, { type: 'geojson', data })
    const line = { type: 'line', source: SOURCE, layout: { 'line-cap': 'round', 'line-join': 'round' } } as const
    m.addLayer({ ...line, id: `${SOURCE}-edge`, paint: { 'line-color': '#fff', 'line-width': 8 } })
    m.addLayer({ ...line, id: SOURCE, paint: { 'line-color': ['get', 'color'], 'line-width': 4 } })
    m.addLayer({
      id: `${SOURCE}-start`,
      type: 'circle',
      source: SOURCE,
      filter: ['==', ['geometry-type'], 'Point'],
      paint: { 'circle-radius': 6, 'circle-color': '#22c55e', 'circle-stroke-width': 2, 'circle-stroke-color': '#fff' },
    })
  } catch {
    // The style hasn't loaded yet; its event syncs again
  }
}

// Render geofence polygons (green = keep_in boundary, red = keep_out hazard)
// plus the in-progress drawing preview. Idempotent per style.
function syncFences(
  m: maplibregl.Map,
  fences: Array<{
    id: string
    name: string
    fence_type: 'keep_in' | 'keep_out'
    points: Array<{ lat: number; lon: number }>
  }>,
  drawing: Array<{ lat: number; lon: number }> | null,
) {
  const FENCES = 'skitak-geofences'
  const DRAWING = 'skitak-fence-drawing'
  try {
    const fenceData: GeoJSON.FeatureCollection = {
      type: 'FeatureCollection',
      features: fences.map((f) => ({
        type: 'Feature',
        properties: { name: f.name, keepOut: f.fence_type === 'keep_out' },
        geometry: {
          type: 'Polygon',
          coordinates: [f.points.map((p) => [p.lon, p.lat])],
        },
      })),
    }
    const existing = m.getSource(FENCES) as maplibregl.GeoJSONSource | undefined
    if (existing) {
      existing.setData(fenceData)
    } else {
      m.addSource(FENCES, { type: 'geojson', data: fenceData })
      m.addLayer({
        id: `${FENCES}-fill`,
        type: 'fill',
        source: FENCES,
        paint: {
          'fill-color': ['case', ['get', 'keepOut'], '#ef4444', '#22c55e'],
          'fill-opacity': 0.12,
        },
      })
      m.addLayer({
        id: `${FENCES}-line`,
        type: 'line',
        source: FENCES,
        paint: {
          'line-color': ['case', ['get', 'keepOut'], '#ef4444', '#22c55e'],
          'line-width': 2,
        },
      })
    }

    // Drawing preview: placed vertices as a line back to the start
    const coords = (drawing ?? []).map((p) => [p.lon, p.lat])
    const drawData: GeoJSON.Feature = {
      type: 'Feature',
      properties: {},
      geometry:
        coords.length >= 2
          ? { type: 'LineString', coordinates: [...coords, coords[0]] }
          : { type: 'MultiPoint', coordinates: coords },
    }
    const drawSource = m.getSource(DRAWING) as maplibregl.GeoJSONSource | undefined
    if (drawSource) {
      drawSource.setData(drawData)
    } else {
      m.addSource(DRAWING, { type: 'geojson', data: drawData })
      m.addLayer({
        id: `${DRAWING}-line`,
        type: 'line',
        source: DRAWING,
        paint: { 'line-color': '#f59e0b', 'line-width': 2, 'line-dasharray': [1, 1] },
      })
      m.addLayer({
        id: `${DRAWING}-pts`,
        type: 'circle',
        source: DRAWING,
        paint: { 'circle-radius': 4, 'circle-color': '#f59e0b' },
      })
    }
  } catch {
    // styledata can fire mid-swap; next event re-syncs
  }
}
