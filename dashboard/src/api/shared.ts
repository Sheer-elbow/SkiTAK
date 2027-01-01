import type { TeamColor } from '@/types'
import { request } from './http'

const BASE = '/api/skitak/shared'

export interface SharedItem {
  uid: string
  kind: 'chat' | 'point'
  text: string // the message, or the point's name
  sender: string
  own: boolean
  teams: string[]
  sent_at: string
  lat?: number
  lon?: number
}

export interface Shared {
  teams: Array<{ id: string; name: string; color: TeamColor }> // an empty ID is everyone
  items: SharedItem[]
}

/** Team chat and shared points: what admins' phones see. */
export const sharedApi = {
  list: () => request<Shared>(BASE),

  send: (body: { team: string } & ({ text: string } | { name: string; lat: number; lon: number })) =>
    request(BASE, { method: 'POST', body: JSON.stringify(body) }),

  removePoint: (uid: string) => request(`${BASE}/${encodeURIComponent(uid)}`, { method: 'DELETE' }),
}
