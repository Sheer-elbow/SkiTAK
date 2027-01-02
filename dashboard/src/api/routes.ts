import type { Line } from '@/lib/routes'
import type { TeamColor } from '@/types'
import { request } from './http'

const BASE = '/api/skitak/routes'

/** Who can see a route, besides its owner. Public is everyone on this SkiTAK. */
export interface Audience {
  is_public: boolean
  teams: string[]
  people: number[]
}

export interface Route extends Audience {
  id: string
  name: string
  points: Line
  own: boolean
  by: string
  to: string[]
}

export interface Routes {
  routes: Route[]
  // To share with
  teams: Array<{ id: string; name: string; color: TeamColor }>
  people: Array<{ id: number; name: string }>
}

export const routesApi = {
  list: () => request<Routes>(BASE),
  save: (route: Audience & { id: string; name: string; points: Line }) =>
    request(BASE, { method: 'POST', body: JSON.stringify(route) }),
  remove: (id: string) => request(`${BASE}/${id}`, { method: 'DELETE' }),
}
