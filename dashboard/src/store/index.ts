import { create } from 'zustand'
import type { Geofence, PlannedRoute } from '@/api'
import type { Client, EmergencyAlert, POI, SavedTeam, Session } from '@/types'

type AuthStatus = 'checking' | 'authenticated' | 'anonymous'

interface AppState {
  // Auth — 'checking' until the session cookie has been validated on load
  authStatus: AuthStatus
  currentUser: string | null
  setAuth: (username: string) => void
  clearAuth: () => void

  // Active session
  activeSession: Session | null
  setActiveSession: (session: Session | null) => void

  // Lasting teams, kept outside sessions
  savedTeams: SavedTeam[]
  setSavedTeams: (teams: SavedTeam[]) => void

  // Planned route for the active session
  plannedRoute: PlannedRoute | null
  setPlannedRoute: (route: PlannedRoute | null) => void

  // Geofences for the active session
  geofences: Geofence[]
  setGeofences: (fences: Geofence[]) => void
  // Click-to-draw state: non-null while the guide is placing polygon points
  drawingFence: Array<{ lat: number; lon: number }> | null
  startDrawingFence: () => void
  addDrawingPoint: (p: { lat: number; lon: number }) => void
  cancelDrawingFence: () => void

  // Live clients — keyed by device (EUD) UID
  clients: Record<string, Client>
  upsertClient: (client: Omit<Client, 'teamName' | 'teamColor'>) => void
  markStaleClients: () => void

  // Emergency alerts (b-a-o-* CoT)
  alerts: EmergencyAlert[]
  upsertAlert: (alert: EmergencyAlert) => void
  dismissAlert: (uid: string) => void

  // A point being added to share: waiting for a click on the map, then where it was
  newPoint: 'choosing' | { lat: number; lon: number } | null
  setNewPoint: (point: AppState['newPoint']) => void

  // POIs
  pois: POI[]
  addPoi: (poi: POI) => void
  removePoi: (id: string) => void

  // UI state
  selectedUid: string | null
  selectClient: (uid: string | null) => void
  sidebarTab: 'clients' | 'chat' | 'session'
  setSidebarTab: (tab: AppState['sidebarTab']) => void
}

const STALE_THRESHOLD_MS = 5 * 60 * 1000  // 5 minutes

/**
 * The team someone is shown in. Their team in the running session comes first,
 * then their first lasting team, so people have a colour when no session is
 * running. Someone in several teams still gets one colour.
 */
function teamOf(
  client: Pick<Client, 'uid' | 'callsign'>,
  { activeSession, savedTeams }: Pick<AppState, 'activeSession' | 'savedTeams'>,
): Pick<Client, 'teamName' | 'teamColor'> {
  const team =
    activeSession?.teams.find((t) =>
      t.members.some((m) => m.tak_uid === client.uid || m.callsign === client.callsign),
    ) ?? savedTeams.find((t) => t.clients.some((c) => c.tak_uids.includes(client.uid)))
  return { teamName: team?.name ?? null, teamColor: team?.color ?? 'Cyan' }
}

function regroup(clients: AppState['clients'], teams: Pick<AppState, 'activeSession' | 'savedTeams'>) {
  return Object.fromEntries(
    Object.entries(clients).map(([uid, c]) => [uid, { ...c, ...teamOf(c, teams) }]),
  )
}

export const useStore = create<AppState>((set) => ({
  authStatus: 'checking',
  currentUser: null,
  setAuth: (username) => set({ authStatus: 'authenticated', currentUser: username }),
  clearAuth: () => set({ authStatus: 'anonymous', currentUser: null }),

  activeSession: null,
  setActiveSession: (session) =>
    set((state) => ({
      activeSession: session,
      clients: regroup(state.clients, { activeSession: session, savedTeams: state.savedTeams }),
      // Route belongs to a session — drop it when the session changes
      plannedRoute: session && session.id === state.activeSession?.id ? state.plannedRoute : null,
    })),

  savedTeams: [],
  setSavedTeams: (savedTeams) =>
    set((state) => ({
      savedTeams,
      clients: regroup(state.clients, { activeSession: state.activeSession, savedTeams }),
    })),

  plannedRoute: null,
  setPlannedRoute: (route) => set({ plannedRoute: route }),

  geofences: [],
  setGeofences: (fences) => set({ geofences: fences }),
  drawingFence: null,
  startDrawingFence: () => set({ drawingFence: [] }),
  addDrawingPoint: (p) =>
    set((state) => ({
      drawingFence: state.drawingFence ? [...state.drawingFence, p] : state.drawingFence,
    })),
  cancelDrawingFence: () => set({ drawingFence: null }),

  clients: {},
  upsertClient: (client) =>
    set((state) => ({
      clients: { ...state.clients, [client.uid]: { ...client, ...teamOf(client, state) } },
    })),
  markStaleClients: () =>
    set((state) => {
      const now = Date.now()
      const updated = Object.fromEntries(
        Object.entries(state.clients).map(([uid, c]) => [
          uid,
          { ...c, isOnline: now - c.lastSeen.getTime() < STALE_THRESHOLD_MS },
        ]),
      )
      return { clients: updated }
    }),

  alerts: [],
  upsertAlert: (alert) =>
    set((state) => ({
      alerts: [...state.alerts.filter((a) => a.uid !== alert.uid), alert],
    })),
  dismissAlert: (uid) =>
    set((state) => ({ alerts: state.alerts.filter((a) => a.uid !== uid) })),

  newPoint: null,
  setNewPoint: (newPoint) => set({ newPoint }),

  pois: [],
  addPoi: (poi) => set((state) => ({ pois: [...state.pois, poi] })),
  removePoi: (id) =>
    set((state) => ({ pois: state.pois.filter((p) => p.id !== id) })),

  selectedUid: null,
  selectClient: (uid) => set({ selectedUid: uid }),

  sidebarTab: 'clients',
  setSidebarTab: (tab) => set({ sidebarTab: tab }),
}))
