import type { SavedTeam, TeamColor } from '@/types'
import { request } from './http'

const BASE = '/api/skitak/teams'

/** Lasting teams, which exist whether or not a session is running. */
export const teamsApi = {
  list: () => request<{ teams: SavedTeam[] }>(BASE).then((r) => r.teams),

  create: (body: { name: string; color: TeamColor }) =>
    request<SavedTeam>(BASE, { method: 'POST', body: JSON.stringify(body) }),

  update: (id: string, body: { name?: string; color?: TeamColor }) =>
    request(`${BASE}/${id}`, { method: 'PATCH', body: JSON.stringify(body) }),

  delete: (id: string) => request(`${BASE}/${id}`, { method: 'DELETE' }),

  /** Also moves the client out of any other team. */
  addClient: (id: string, clientId: string) =>
    request(`${BASE}/${id}/clients/${clientId}`, { method: 'PUT', body: '{}' }),

  removeClient: (id: string, clientId: string) =>
    request(`${BASE}/${id}/clients/${clientId}`, { method: 'DELETE' }),
}
