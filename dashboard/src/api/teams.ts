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

  /** Add someone, or change whether they are an instructor. Their other teams stay as they are. */
  putClient: (id: string, clientId: string, instructor: boolean) =>
    request(`${BASE}/${id}/clients/${clientId}`, {
      method: 'PUT',
      body: JSON.stringify({ instructor }),
    }),

  removeClient: (id: string, clientId: string) =>
    request(`${BASE}/${id}/clients/${clientId}`, { method: 'DELETE' }),
}
