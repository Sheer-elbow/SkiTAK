import { useState } from 'react'
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { clientsApi, type ClientRecord } from '@/api/clients'
import { teamsApi } from '@/api/teams'
import { ColorPicker } from '@/components/ColorPicker'
import { InviteCard } from '@/components/InviteCard'
import { useSavedTeams } from '@/hooks/useTeams'
import { useStore } from '@/store'
import { TEAM_COLORS, type SavedTeam, type TeamColor } from '@/types'

export function TeamsPage() {
  const { data: teams = [], isLoading, isError } = useSavedTeams()
  const { data: clients = [] } = useQuery({ queryKey: ['clients'], queryFn: clientsApi.list })
  const activeSession = useStore((s) => s.activeSession)

  return (
    <div className="h-full overflow-y-auto">
      <div className="p-6 max-w-3xl mx-auto space-y-4">
        <div>
          <h1 className="text-lg font-semibold">Teams</h1>
          <p className="text-sm text-gray-400 mt-1">
            People see and chat with others in their teams, on their phones. Someone can be in
            several teams. Instructors see every team they look after. Only admins see everyone,
            and you choose those on the Clients page.
          </p>
          {activeSession && (
            <p className="text-sm text-accent-amber mt-1">
              "{activeSession.name}" is running with its own copy of its teams. To change those,
              use the Session tab on the Live Map.
            </p>
          )}
        </div>

        <NewTeam />

        {isLoading && <p className="text-sm text-gray-400">Loading teams…</p>}
        {isError && <p className="text-sm text-accent-red">Could not load your teams.</p>}
        {!isLoading && !isError && teams.length === 0 && (
          <p className="text-sm text-gray-400">No teams yet. Create your first one above.</p>
        )}
        {teams.map((team) => (
          <TeamCard key={team.id} team={team} clients={clients} />
        ))}
      </div>
    </div>
  )
}

/** Run a change, then reload the teams everywhere they are shown. */
function useTeamChange() {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (change: () => Promise<unknown>) => change(),
    onSettled: () => queryClient.invalidateQueries({ queryKey: ['saved-teams'] }),
  })
}

function NewTeam() {
  const [name, setName] = useState('')
  const [color, setColor] = useState<TeamColor>('Cyan')
  const change = useTeamChange()

  function handleSubmit(e: React.FormEvent) {
    e.preventDefault()
    if (!name.trim()) return
    change.mutate(() => teamsApi.create({ name: name.trim(), color }), {
      onSuccess: () => setName(''),
    })
  }

  return (
    <form
      onSubmit={handleSubmit}
      className="bg-surface-raised border border-surface-border rounded-xl p-4 space-y-3"
    >
      <input
        value={name}
        onChange={(e) => setName(e.target.value)}
        maxLength={64}
        placeholder="New team name"
        aria-label="New team name"
        className="w-full bg-surface border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-1 focus:ring-accent"
      />
      <div className="flex items-center gap-3">
        <ColorPicker value={color} onChange={setColor} />
        <button
          type="submit"
          disabled={!name.trim() || change.isPending}
          className="bg-accent hover:bg-blue-500 disabled:opacity-40 rounded-lg px-3 py-1.5 text-sm font-medium transition-colors"
        >
          Create team
        </button>
      </div>
      {change.isError && <p className="text-xs text-accent-red">Could not create the team.</p>}
    </form>
  )
}

function TeamCard({ team, clients }: {
  team: SavedTeam
  clients: ClientRecord[]
}) {
  const [editing, setEditing] = useState(false)
  const [confirmingDelete, setConfirmingDelete] = useState(false)
  const [name, setName] = useState(team.name)
  const [color, setColor] = useState<TeamColor>(team.color)
  const change = useTeamChange()

  const queryClient = useQueryClient()
  const [newName, setNewName] = useState('')
  const invite = useMutation({
    mutationFn: async (person: { id: string; display_name: string }) => {
      const { join_url } = await clientsApi.invite(person.id, {
        team_name: team.name,
        team_color: team.color,
      })
      return { ...person, url: join_url }
    },
  })
  const addNew = useMutation({
    mutationFn: async (display_name: string) => {
      const person = await clientsApi.create({ display_name })
      await teamsApi.putClient(team.id, person.id, false)
      return person
    },
    onSuccess: (person) => {
      setNewName('')
      invite.mutate(person)
    },
    onSettled: () =>
      Promise.all([
        queryClient.invalidateQueries({ queryKey: ['saved-teams'] }),
        queryClient.invalidateQueries({ queryKey: ['clients'] }),
      ]),
  })
  const nameTaken = clients.some(
    (c) => c.display_name.trim().toLowerCase() === newName.trim().toLowerCase(),
  )

  function handleAddNew(e: React.FormEvent) {
    e.preventDefault()
    if (newName.trim() && !nameTaken) addNew.mutate(newName.trim())
  }

  const others = clients.filter((c) => !team.clients.some((m) => m.id === c.id))

  function startEditing() {
    setName(team.name)
    setColor(team.color)
    setEditing(true)
  }

  function handleSave(e: React.FormEvent) {
    e.preventDefault()
    if (!name.trim()) return
    change.mutate(() => teamsApi.update(team.id, { name: name.trim(), color }), {
      onSuccess: () => setEditing(false),
    })
  }

  return (
    <section
      aria-label={team.name}
      className="bg-surface-raised border border-surface-border rounded-xl p-4 space-y-3"
    >
      {editing ? (
        <form onSubmit={handleSave} className="space-y-3">
          <input
            value={name}
            onChange={(e) => setName(e.target.value)}
            maxLength={64}
            aria-label="Team name"
            className="w-full bg-surface border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-1 focus:ring-accent"
          />
          <div className="flex items-center gap-3 text-sm">
            <ColorPicker value={color} onChange={setColor} />
            <button type="button" onClick={() => setEditing(false)} className="text-gray-400">
              Cancel
            </button>
            <button
              type="submit"
              disabled={!name.trim() || change.isPending}
              className="text-accent hover:text-blue-300 disabled:opacity-40 font-medium"
            >
              Save
            </button>
          </div>
        </form>
      ) : (
        <div className="flex items-center gap-2">
          <span
            className="w-3 h-3 rounded-full flex-shrink-0"
            style={{ background: TEAM_COLORS[team.color] ?? '#888' }}
          />
          <h2 className="font-medium text-sm truncate">{team.name}</h2>
          <span className="text-xs text-gray-500 flex-shrink-0">
            {team.clients.length} {team.clients.length === 1 ? 'person' : 'people'}
          </span>
          <div className="ml-auto flex gap-3 text-xs flex-shrink-0">
            {confirmingDelete ? (
              <>
                <span className="text-gray-400">Delete this team?</span>
                <button
                  onClick={() => change.mutate(() => teamsApi.delete(team.id))}
                  disabled={change.isPending}
                  className="text-accent-red hover:text-red-300"
                >
                  Delete
                </button>
                {/* Last, so a double-click on Delete lands on Keep */}
                <button onClick={() => setConfirmingDelete(false)} className="text-gray-400">
                  Keep
                </button>
              </>
            ) : (
              <>
                <button onClick={startEditing} className="text-accent hover:text-blue-300">
                  Edit
                </button>
                <button
                  onClick={() => setConfirmingDelete(true)}
                  className="text-gray-400 hover:text-white"
                  title="People and past sessions are kept"
                >
                  Delete
                </button>
              </>
            )}
          </div>
        </div>
      )}

      {team.clients.length > 0 && (
        <ul className="flex flex-wrap gap-2">
          {team.clients.map((c) => (
            <li
              key={c.id}
              className="flex items-center gap-2 bg-surface border border-surface-border rounded-full pl-3 pr-2 py-1 text-xs"
            >
              {c.display_name}
              <button
                onClick={() => change.mutate(() => teamsApi.putClient(team.id, c.id, !c.instructor))}
                disabled={change.isPending}
                aria-pressed={c.instructor}
                aria-label={`${c.display_name} is an instructor for ${team.name}`}
                title={c.instructor ? 'Make them a team member' : 'Make them an instructor'}
                className={c.instructor ? 'text-accent' : 'text-gray-500 hover:text-white'}
              >
                {c.instructor ? 'Instructor' : 'Member'}
              </button>
              {c.tak_uids.length === 0 && <span className="text-accent-amber">no phone yet</span>}
              <button
                onClick={() => invite.mutate(c)}
                disabled={invite.isPending}
                aria-label={`Invite ${c.display_name} to join ${team.name} with the SkiTAK app`}
                title="Make a link for the SkiTAK app on their phone"
                className="text-accent hover:text-blue-300"
              >
                Invite
              </button>
              <button
                onClick={() => change.mutate(() => teamsApi.removeClient(team.id, c.id))}
                disabled={change.isPending}
                aria-label={`Remove ${c.display_name} from ${team.name}`}
                className="text-gray-500 hover:text-white"
              >
                ✕
              </button>
            </li>
          ))}
        </ul>
      )}

      {invite.data && (
        <InviteCard
          key={invite.data.url}
          title={`Invite for ${invite.data.display_name} to ${team.name}`}
          note={`Send it to ${invite.data.display_name} only. They stay in the team until you remove them.`}
          team={team.name}
          url={invite.data.url}
          onCancel={() => {
            const { id } = invite.data
            change.mutate(() => clientsApi.cancelInvite(id), { onSuccess: () => invite.reset() })
          }}
          onClose={() => invite.reset()}
        />
      )}
      {invite.isError && (
        <p className="text-xs text-accent-red">Could not make an invite. Please try again.</p>
      )}

      {others.length > 0 && (
        <select
          value=""
          disabled={change.isPending}
          onChange={(e) => {
            const clientId = e.target.value
            if (clientId) change.mutate(() => teamsApi.putClient(team.id, clientId, false))
          }}
          aria-label={`Add someone to ${team.name}`}
          className="w-full bg-surface border border-surface-border rounded-md px-2 py-1.5 text-xs text-gray-300"
        >
          <option value="">Add someone from the Clients page…</option>
          {others.map((c) => (
            <option key={c.id} value={c.id}>
              {c.display_name} ({c.callsign})
            </option>
          ))}
        </select>
      )}
      <form onSubmit={handleAddNew} className="flex gap-2">
        <input
          value={newName}
          onChange={(e) => setNewName(e.target.value)}
          maxLength={64}
          placeholder="Name of someone new"
          aria-label={`Name of someone new for ${team.name}`}
          className="flex-1 min-w-0 bg-surface border border-surface-border rounded-lg px-3 py-1.5 text-sm focus:outline-none focus:ring-1 focus:ring-accent"
        />
        <button
          type="submit"
          disabled={!newName.trim() || nameTaken || addNew.isPending}
          className="bg-accent hover:bg-blue-500 disabled:opacity-40 rounded-lg px-3 py-1.5 text-sm font-medium"
        >
          Add and invite
        </button>
      </form>
      {nameTaken && newName.trim() && (
        <p className="text-xs text-accent-amber">
          You already have someone called that. Pick them from the list, or add a last name.
        </p>
      )}
      {addNew.isError && (
        <p className="text-xs text-accent-red">
          Could not finish adding them. Check the list above before you try again.
        </p>
      )}
      {change.isError && (
        <p className="text-xs text-accent-red">That change did not save. Please try again.</p>
      )}
    </section>
  )
}
