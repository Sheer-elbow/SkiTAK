import { useEffect } from 'react'
import { io, type Socket } from 'socket.io-client'
import { useQueryClient } from '@tanstack/react-query'
import { useStore } from '@/store'

// OpenTAKServer pushes live updates over Socket.IO (namespace /socket.io,
// same-origin session cookie auth):
//   point — EUD position updates (from the CoT parser)
//   alert — an SOS was sent or cancelled
//   eud   — device connect/status changes

interface PointEvent {
  uid: string
  device_uid: string
  latitude: number
  longitude: number
  ce: number | null
  hae: number | null
  course: number | null
  speed: number | null
  battery: number | null
  timestamp: string
  callsign: string | null
  type: string | null
}

export function useOtsSocket() {
  const queryClient = useQueryClient()

  useEffect(() => {
    const socket: Socket = io('/socket.io', {
      path: '/socket.io',
      transports: ['websocket', 'polling'],
      withCredentials: true,
    })

    socket.on('point', handlePoint)
    socket.on('alert', () => void queryClient.invalidateQueries({ queryKey: ['shared'] }))
    socket.on('skitak_geofence', handleGeofence)

    const staleInterval = setInterval(
      () => useStore.getState().markStaleClients(),
      30_000,
    )

    return () => {
      clearInterval(staleInterval)
      socket.close()
    }
  }, [queryClient])
}

function handlePoint(p: PointEvent) {
  if (p.latitude == null || p.longitude == null) return
  const uid = p.device_uid ?? p.uid
  // A marker that a phone shared, not where the phone is
  if (!uid || p.uid !== uid) return

  // Read fresh state — this handler outlives renders (no stale closures)
  useStore.getState().upsertClient({
    uid,
    callsign: p.callsign ?? uid,
    position: {
      lat: p.latitude,
      lon: p.longitude,
      altitudeM: p.hae ?? undefined,
      accuracyM: p.ce ?? undefined,
    },
    speedMs: p.speed,
    courseDeg: p.course,
    batteryPct: p.battery,
    heartRateBpm: null,
    lastSeen: p.timestamp ? new Date(p.timestamp) : new Date(),
    isOnline: true,
  })
}

interface GeofenceEvent {
  geofence_id: string
  geofence_name: string
  fence_type: 'keep_in' | 'keep_out'
  event_type: 'violation' | 'cleared'
  tak_uid: string
  callsign: string | null
  lat: number
  lon: number
}

function handleGeofence(g: GeofenceEvent) {
  const { upsertAlert, dismissAlert } = useStore.getState()
  const uid = `geofence-${g.geofence_id}-${g.tak_uid}`
  if (g.event_type === 'cleared') {
    dismissAlert(uid)
    return
  }
  upsertAlert({
    uid,
    senderUid: g.tak_uid,
    callsign: g.callsign,
    alertType: g.fence_type === 'keep_in' ? 'geofence-exit' : 'geofence-enter',
    location: { lat: g.lat, lon: g.lon },
    startedAt: new Date().toISOString(),
    geofenceName: g.geofence_name,
  })
}
