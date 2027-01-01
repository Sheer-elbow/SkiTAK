import type { TeamColor } from '@/types'
import { request } from './http'

const BASE = '/api/skitak/shared'

export interface SharedItem {
  uid: string
  kind: 'chat' | 'point'
  text: string // the message, or the point's name
  sender: string
  sender_id: string
  own: boolean
  to: string[]
  sent_at: string
  lat?: number
  lon?: number
}

export interface Shared {
  teams: Array<{ id: string; name: string; color: TeamColor }> // an empty ID is everyone
  people: Array<{ id: string; name: string }>
  items: SharedItem[]
}

/** Chat and shared points: what admins' phones see, and your own direct messages. */
export const sharedApi = {
  list: () => request<Shared>(BASE),

  send: (body: { to: string } & ({ text: string } | { name: string; lat: number; lon: number })) =>
    request(BASE, { method: 'POST', body: JSON.stringify(body) }),

  removePoint: (uid: string) => request(`${BASE}/${encodeURIComponent(uid)}`, { method: 'DELETE' }),
}
