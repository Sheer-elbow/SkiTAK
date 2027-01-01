// Reading, measuring and writing routes. The iPhone app does the same
// (ios/SkiTAK/Map/RouteLine.swift), so the server never gets the files.
import { escapeHtml } from './html'

/** [latitude, longitude], and perhaps a height in metres */
export type Line = number[][]

const MAX_FILE = 5 * 1024 * 1024
const MAX_POINTS = 400 // server/skitak/routes.py
export const MAX_NAME = 64
const COLORS = ['#d6249f', '#ea580c', '#7c3aed', '#0e7490'] // not those of pistes

export const routeColor = (id: string) => COLORS[parseInt(id.slice(0, 2), 16) % COLORS.length]

/** Only the name and the line are kept: no times, heart rates or anything else. */
export async function readGpx(file: File): Promise<{ name: string; points: Line }> {
  if (file.size > MAX_FILE) throw new Error('That file is over 5 MB')
  const gpx = new DOMParser().parseFromString(await file.text(), 'application/xml')
  const all = (tag: string) => Array.from(gpx.getElementsByTagNameNS('*', tag))
  if (gpx.documentElement.localName !== 'gpx' || all('parsererror').length) {
    throw new Error("That isn't a GPX file")
  }
  const tag = ['trkpt', 'rtept', 'wpt'].find((t) => all(t).length > 1)
  let points: Line = (tag ? all(tag) : []).flatMap((point) => {
    const [lat, lon] = ['lat', 'lon'].map((a) => parseFloat(point.getAttribute(a) ?? ''))
    if (!(Math.abs(lat) <= 85 && Math.abs(lon) <= 180)) return []
    const height = parseFloat(point.getElementsByTagNameNS('*', 'ele')[0]?.textContent ?? '')
    return [height >= -500 && height <= 9000 ? [lat, lon, height] : [lat, lon]]
  })
  if (points.length < 2) throw new Error('There is no route in that file')
  // thin() can take the square of this, so very long ones are first cut evenly
  const step = Math.floor(points.length / 20_000) + 1
  points = points.filter((_, i) => i % step === 0 || i === points.length - 1)
  for (let metres = 3; points.length > MAX_POINTS; metres *= 1.5) points = thin(points, metres)
  const name = all('name').find((n) => ['trk', 'rte', 'metadata'].includes(n.parentElement?.localName ?? ''))
  return { name: (name?.textContent?.trim() || file.name.replace(/\.gpx$/i, '')).slice(0, MAX_NAME), points }
}

/** Leaves out points within so many metres of the line without them (Douglas-Peucker). */
function thin(points: Line, metres: number): Line {
  const across = Math.cos((points[0][0] * Math.PI) / 180)
  const flat = points.map(([lat, lon]) => [lon * 111_320 * across, lat * 111_320])
  const keep = new Set([0, points.length - 1])
  const parts = [[0, points.length - 1]]
  for (let part = parts.pop(); part; part = parts.pop()) {
    const [from, to] = part
    const [[ax, ay], [bx, by]] = [flat[from], flat[to]]
    const length2 = (bx - ax) ** 2 + (by - ay) ** 2
    let furthest = metres, index = 0
    for (let i = from + 1; i < to; i++) {
      const [x, y] = flat[i]
      const along = length2 ? Math.max(0, Math.min(1, ((x - ax) * (bx - ax) + (y - ay) * (by - ay)) / length2)) : 0
      const away = Math.hypot(x - ax - along * (bx - ax), y - ay - along * (by - ay))
      if (away > furthest) [furthest, index] = [away, i]
    }
    if (index) {
      keep.add(index)
      parts.push([from, index], [index, to])
    }
  }
  return points.filter((_, i) => keep.has(i))
}

/** "2.6 km · 465 m down", with heights only if every point has one */
export function describe(points: Line): string {
  let distance = 0, up = 0, down = 0, level = points[0]?.[2]
  points.forEach(([lat, lon, height], i) => {
    if (i === 0) return
    const [lat0, lon0] = points[i - 1]
    const across = Math.cos((((lat + lat0) / 2) * Math.PI) / 180)
    distance += 111_195 * Math.hypot(lat - lat0, (lon - lon0) * across)
    // Small ups and downs are mostly GPS error
    if (Math.abs(height - level) >= 10 || i === points.length - 1) {
      if (height > level) up += height - level
      else down += level - height
      level = height
    }
  })
  const parts = [distance < 1000 ? `${Math.round(distance)} m` : `${(distance / 1000).toFixed(1)} km`]
  if (points.every((p) => p.length > 2)) {
    if (Math.round(down)) parts.push(`${Math.round(down)} m down`)
    if (Math.round(up)) parts.push(`${Math.round(up)} m up`)
  }
  return parts.join(' · ')
}

const tiles = new Map<string, Promise<ImageData | null>>()

/** Adds heights from the 3D map's, where it has them: around the ski areas. */
export async function withHeights(points: Line): Promise<Line> {
  if (points.every((p) => p.length > 2)) return points
  const found = await Promise.all(points.map(async ([lat, lon]) => {
    const size = 2 ** 13
    const x = ((lon + 180) / 360) * size
    const y = ((1 - Math.asinh(Math.tan((lat * Math.PI) / 180)) / Math.PI) / 2) * size
    const path = `/heights/13/${Math.floor(x)}/${Math.floor(y)}.webp`
    if (!tiles.has(path)) tiles.set(path, loadTile(path))
    const tile = await tiles.get(path)
    if (!tile) return []
    const at = 4 * (Math.floor((y % 1) * 256) * 256 + Math.floor((x % 1) * 256))
    const [red, green, blue] = tile.data.slice(at, at + 3)
    return [Math.round(red * 256 + green + blue / 256 - 32768)]
  }))
  const isComplete = found.every((height) => height.length)
  return points.map(([lat, lon], i) => (isComplete ? [lat, lon, ...found[i]] : [lat, lon]))
}

async function loadTile(path: string): Promise<ImageData | null> {
  try {
    const image = new Image()
    image.src = path
    await image.decode()
    const canvas = Object.assign(document.createElement('canvas'), { width: 256, height: 256 })
    const context = canvas.getContext('2d')!
    context.drawImage(image, 0, 0)
    return context.getImageData(0, 0, 256, 256)
  } catch {
    return null // outside the area, or no signal
  }
}

/** Saves a file that Garmin, Strava, Komoot and most map apps read. */
export function exportGpx(name: string, points: Line) {
  const line = points.map(([lat, lon, height]) =>
    `<trkpt lat="${lat}" lon="${lon}">${height == null ? '' : `<ele>${height}</ele>`}</trkpt>`).join('\n')
  const gpx = '<?xml version="1.0" encoding="UTF-8"?>\n'
    + '<gpx version="1.1" creator="SkiTAK" xmlns="http://www.topografix.com/GPX/1/1">\n'
    + `<trk><name>${escapeHtml(name)}</name><trkseg>\n${line}\n</trkseg></trk>\n</gpx>\n`
  const link = document.createElement('a')
  link.href = URL.createObjectURL(new Blob([gpx], { type: 'application/gpx+xml' }))
  link.download = `${name.replace(/[^\p{L}\p{N} _-]/gu, '').trim() || 'route'}.gpx`
  link.click()
  setTimeout(() => URL.revokeObjectURL(link.href), 10_000)
}
