import { SkierAccess } from './SkierAccess'
import { useState } from 'react'
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { clientsApi, ClientRecord, SessionSummary } from '@/api/clients'
import { ACTIVITY_LABELS } from '@/types'
import { formatDistanceToNow, format } from 'date-fns'


interface Props {
  client: ClientRecord
  onClose: () => void
  onDeleted: () => void
}

export function ClientDetail({ client, onClose, onDeleted }: Props) {

  // The list's copy has no sessions, so show it only until the full record arrives
  const { data = client, isError } = useQuery({
    queryKey: ['client', client.id],
    queryFn: () => clientsApi.get(client.id),
    placeholderData: client,
  })

  const [deleting, setDeleting] = useState(false)
  const [editing, setEditing] = useState(false)

  async function handleDelete() {
    if (!confirm(`Remove ${data.display_name} from your client list? Their session history will also be removed.`)) return
    setDeleting(true)
    try {
      await clientsApi.delete(data.id)
      onDeleted()
    } finally {
      setDeleting(false)
    }
  }

  return (
    <div className="flex flex-col h-full">
      {/* Header */}
      <div className="flex items-start justify-between px-6 py-4 border-b border-surface-border">
        <div className="flex items-center gap-3">
          <div className="w-10 h-10 rounded-full bg-accent flex items-center justify-center font-bold text-sm uppercase">
            {data.display_name.slice(0, 2)}
          </div>
          <div>
            <h2 className="font-semibold">{data.display_name}</h2>
            <p className="text-xs text-gray-400 font-mono">{data.callsign}</p>
          </div>
        </div>
        <button onClick={onClose} className="text-gray-400 hover:text-white text-xl" aria-label="Close">×</button>
      </div>

      <div className="flex-1 overflow-y-auto">
        {/* Stats strip */}
        <div className="grid grid-cols-3 divide-x divide-surface-border border-b border-surface-border">
          <Stat label="Sessions" value={String(data.total_sessions)} />
          <Stat label="Distance" value={`${data.total_distance_km.toFixed(0)} km`} />
          <Stat
            label="Last seen"
            value={data.last_seen_at
              ? formatDistanceToNow(new Date(data.last_seen_at), { addSuffix: true })
              : 'Never'}
          />
        </div>

        <div className="px-6 py-5 space-y-6">
          {/* Contact info */}
          <Section title="Contact">
            <InfoRow label="Email" value={data.email} />
            <InfoRow label="Phone" value={data.phone} />
            {data.notes && (
              <div className="mt-2 text-sm text-gray-300 bg-surface rounded-lg px-3 py-2 leading-relaxed">
                {data.notes}
              </div>
            )}
          </Section>

          <Section title="Who they see">
            <SeesEveryone client={data} />
          </Section>

          <Section title="TAK Aware · Enrolment">
            <SkierAccess key={data.callsign} client={data} />
          </Section>

          {/* Session history */}
          <Section title="Session history">
            {!data.sessions?.length ? (
              <p className="text-sm text-gray-500">
                {data.sessions
                  ? 'No finished sessions yet.'
                  : isError ? 'Could not load the sessions. Please try again.' : 'Loading…'}
              </p>
            ) : (
              <div className="space-y-2">
                {data.sessions.map((s) => (
                  <SessionRow key={s.id} session={s} />
                ))}
              </div>
            )}
          </Section>
        </div>
      </div>

      {/* Footer actions */}
      <div className="px-6 py-4 border-t border-surface-border flex justify-end">
        <button
          onClick={handleDelete}
          disabled={deleting}
          className="text-xs text-accent-red hover:text-red-300 disabled:opacity-40"
        >
          {deleting ? 'Removing…' : 'Remove client'}
        </button>
      </div>
    </div>
  )
}

function SeesEveryone({ client }: { client: ClientRecord }) {
  const queryClient = useQueryClient()
  const change = useMutation({
    mutationFn: (sees_everyone: boolean) => clientsApi.update(client.id, { sees_everyone }),
    onSettled: () =>
      Promise.all([
        queryClient.invalidateQueries({ queryKey: ['client', client.id] }),
        queryClient.invalidateQueries({ queryKey: ['clients'] }),
      ]),
  })
  return (
    <div className="space-y-1">
      <label className="flex items-center gap-2 text-sm">
        <input
          type="checkbox"
          checked={client.sees_everyone}
          disabled={change.isPending}
          onChange={(e) => change.mutate(e.target.checked)}
        />
        Admin: their phone sees everyone
      </label>
      <p className="text-xs text-gray-500">
        {client.sees_everyone
          ? 'Everyone can see and message them too.'
          : 'They see only the people in their teams, and admins.'}
      </p>
      {change.isError && (
        <p className="text-xs text-accent-red">That change did not save. Please try again.</p>
      )}
    </div>
  )
}

function Stat({ label, value }: { label: string; value: string }) {
  return (
    <div className="px-4 py-3 text-center">
      <p className="text-lg font-semibold">{value}</p>
      <p className="text-xs text-gray-500">{label}</p>
    </div>
  )
}

function Section({ title, children }: { title: string; children: React.ReactNode }) {
  return (
    <div>
      <h3 className="text-xs text-gray-400 uppercase tracking-wider mb-3">{title}</h3>
      {children}
    </div>
  )
}

function InfoRow({ label, value }: { label: string; value: string | null | undefined }) {
  if (!value) return null
  return (
    <div className="flex justify-between gap-4 text-sm py-1">
      <span className="text-gray-500">{label}</span>
      <span className="text-gray-200 min-w-0 break-words">{value}</span>
    </div>
  )
}

function SessionRow({ session }: { session: SessionSummary }) {
  return (
    <div className="bg-surface rounded-lg px-3 py-2.5">
      <div className="flex items-start justify-between">
        <div className="flex-1 min-w-0">
          <p className="text-sm font-medium truncate">{session.name}</p>
          <p className="text-xs text-gray-500 mt-0.5">
            {ACTIVITY_LABELS[session.activity_type as keyof typeof ACTIVITY_LABELS] ?? session.activity_type}
            {session.started_at && ` · ${format(new Date(session.started_at), 'd MMM yyyy')}`}
          </p>
        </div>
        <div className="text-right ml-3 flex-shrink-0">
          {session.distance_km != null && (
            <p className="text-sm font-medium">{Number(session.distance_km).toFixed(1)} km</p>
          )}
          {session.max_speed_kph != null && (
            <p className="text-xs text-gray-500">{session.max_speed_kph.toFixed(0)} km/h max</p>
          )}
        </div>
      </div>
    </div>
  )
}
