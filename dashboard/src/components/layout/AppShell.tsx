import type { ReactNode } from 'react'
import { Link, Outlet, useLocation, useNavigate } from 'react-router-dom'
import { logout } from '@/api'
import { sharedApi } from '@/api/shared'
import { useOtsSocket } from '@/hooks/useOtsSocket'
import { useShared, useSharedChange } from '@/hooks/useShared'
import { useTeamsSync } from '@/hooks/useTeams'
import { useStore } from '@/store'
import type { Position } from '@/types'
import clsx from 'clsx'

export function AppShell() {
  useOtsSocket()
  useTeamsSync()

  const clients = useStore((s) => s.clients)
  const activeSession = useStore((s) => s.activeSession)
  const clearAuth = useStore((s) => s.clearAuth)
  const location = useLocation()
  const navigate = useNavigate()

  const onlineCount = Object.values(clients).filter((c) => c.isOnline).length

  async function handleLogout() {
    await logout().catch(() => {})
    clearAuth()
    navigate('/login')
  }

  return (
    <div className="flex flex-col h-full bg-surface">
      {/* ── Top nav ───────────────────────────────────────────────── */}
      <nav className="flex items-center sm:gap-1 px-1 sm:px-4 h-11 border-b border-surface-border flex-shrink-0">
        <span className="hidden sm:block font-bold text-sm mr-3 tracking-tight">SkiTAK</span>

        <NavLink to="/"         label="Live Map" active={location.pathname === '/'} />
        <NavLink to="/clients"  label="Clients"  active={location.pathname === '/clients'} />
        <NavLink to="/teams"    label="Teams"    active={location.pathname === '/teams'} />
        <NavLink to="/sessions" label="Sessions" active={location.pathname.startsWith('/sessions')} />

        <div className="ml-auto flex items-center gap-2">
          {onlineCount > 0 && (
            <div className="hidden sm:flex items-center gap-1.5 text-xs text-gray-400">
              <span className="w-2 h-2 rounded-full bg-accent-green animate-pulse" />
              {onlineCount} online
            </div>
          )}
          {activeSession && (
            <span className="hidden sm:block text-xs bg-accent/20 text-accent px-2 py-0.5 rounded-full max-w-[140px] truncate">
              {activeSession.name}
            </span>
          )}
          <button
            onClick={handleLogout}
            className="text-xs text-gray-500 hover:text-gray-200 px-1 sm:px-2 py-1 whitespace-nowrap"
          >
            Sign out
          </button>
        </div>
      </nav>

      <EmergencyBanner />

      {/* ── Page content (rendered by router) ─────────────────────── */}
      <div className="flex-1 min-h-0">
        <Outlet />
      </div>
    </div>
  )
}

function EmergencyBanner() {
  const sos = useShared().data?.sos ?? []
  const clearSos = useSharedChange(sharedApi.clearSos)
  const alerts = useStore((s) => s.alerts)
  const dismissAlert = useStore((s) => s.dismissAlert)

  return (
    <div className="flex-shrink-0">
      {sos.map(({ uid, name, started_at, lat, lon }) => (
        <Banner
          key={uid}
          icon="🆘"
          className="bg-accent-red/95"
          title={`SOS from ${name}`}
          senderUid={uid}
          location={lat != null && lon != null ? { lat, lon } : null}
          startedAt={started_at}
        >
          <button
            disabled={clearSos.isPending}
            onClick={() => {
              if (confirm(`Is ${name} confirmed OK? This clears the SOS for everyone.`)) clearSos.mutate(uid)
            }}
            className="ml-auto rounded bg-white px-3 py-1.5 text-xs font-semibold text-accent-red disabled:opacity-60"
          >
            {clearSos.isError ? 'Not cleared. Try again' : 'Confirmed OK'}
          </button>
        </Banner>
      ))}
      {alerts.map((alert) => (
        <Banner
          key={alert.uid}
          icon="⚠️"
          className="bg-amber-600/95"
          title={`GEOFENCE — ${alert.callsign ?? alert.senderUid} ${
            alert.alertType === 'geofence-exit' ? 'left' : 'entered'
          } "${alert.geofenceName}"`}
          senderUid={alert.senderUid}
          location={alert.location}
          startedAt={alert.startedAt}
        >
          <button
            onClick={() => dismissAlert(alert.uid)}
            className="ml-auto text-white/70 hover:text-white text-xs font-medium"
          >
            Dismiss
          </button>
        </Banner>
      ))}
    </div>
  )
}

function Banner({ icon, className, title, senderUid, location, startedAt, children }: {
  icon: string
  className: string
  title: string
  senderUid: string
  location: Position | null
  startedAt: string
  children: ReactNode
}) {
  const selectClient = useStore((s) => s.selectClient)
  return (
    <div className={clsx('flex flex-wrap items-center gap-x-3 px-4 py-2 text-sm text-white', className)}>
      <span className="text-lg animate-pulse">{icon}</span>
      <span className="font-semibold">{title}</span>
      {location && (
        <button
          onClick={() => selectClient(senderUid)}
          className="underline underline-offset-2 text-white/90 hover:text-white"
        >
          {location.lat.toFixed(5)}, {location.lon.toFixed(5)}
        </button>
      )}
      <span className="text-white/70 text-xs">{new Date(startedAt).toLocaleTimeString()}</span>
      {children}
    </div>
  )
}

function NavLink({ to, label, active }: { to: string; label: string; active: boolean }) {
  return (
    <Link
      to={to}
      className={clsx(
        'px-1.5 sm:px-3 py-1.5 rounded-md text-sm font-medium whitespace-nowrap transition-colors',
        active
          ? 'bg-surface-raised text-white'
          : 'text-gray-400 hover:text-white hover:bg-surface-raised',
      )}
    >
      {label}
    </Link>
  )
}
