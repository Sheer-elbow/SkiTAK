import { useEffect, useRef, useState } from 'react'
import clsx from 'clsx'
import { routesApi, type Audience, type Route, type Routes } from '@/api/routes'
import { useRouteChange, useRoutes } from '@/hooks/useRoutes'
import { MAX_NAME, describe, exportGpx, readGpx, routeColor, withHeights } from '@/lib/routes'
import { useStore } from '@/store'
import { TEAM_COLORS } from '@/types'

const heading = 'text-xs text-gray-400 uppercase tracking-wider'
const mainButton = 'flex-1 rounded-lg px-3 py-2 text-sm font-medium bg-accent text-white disabled:opacity-40'
const button = 'flex-1 rounded-lg px-3 py-2 text-sm font-medium bg-surface-raised border border-surface-border text-gray-200'

/** Routes to plan, upload and share. */
export function RoutesPanel() {
  const { data, isError } = useRoutes()
  const draft = useStore((s) => s.routeDraft)
  const setDraft = useStore((s) => s.setRouteDraft)
  const fileInput = useRef<HTMLInputElement>(null)
  const [error, setError] = useState('')
  useEffect(() => () => setDraft(null), [])

  async function upload(e: React.ChangeEvent<HTMLInputElement>) {
    const file = e.target.files?.[0]
    e.target.value = ''
    if (!file) return
    setError('')
    try {
      const { name, points } = await readGpx(file)
      setDraft({ id: crypto.randomUUID(), name, points, isDrawing: false })
      useStore.getState().lookAt(points)
    } catch (e) {
      setError((e as Error).message)
    }
  }

  if (draft && data) return <RouteForm key={draft.id} choices={data} />

  const routes = data?.routes ?? []
  const groups = [
    { title: 'Yours', list: routes.filter((r) => r.own) },
    { title: 'Shared with you or a team', list: routes.filter((r) => !r.own && r.to.length > 0) },
    { title: 'Public', list: routes.filter((r) => !r.own && r.to.length === 0) },
  ]
  return (
    <div className="p-3 space-y-4">
      <div className="flex gap-2">
        <button
          className={mainButton}
          disabled={!data}
          onClick={() => setDraft({ id: crypto.randomUUID(), name: '', points: [], isDrawing: true })}
        >
          Draw a route
        </button>
        <button className={button} disabled={!data} onClick={() => fileInput.current?.click()}>Upload GPX</button>
      </div>
      <input ref={fileInput} type="file" accept=".gpx" className="hidden" onChange={upload} aria-label="GPX file" />
      {error && <p className="text-sm text-accent-red">{error}</p>}
      {data && routes.length === 0 && (
        <p className="py-4 text-center text-gray-500 text-sm">No routes yet</p>
      )}
      {isError && <p className="text-sm text-accent-red">Couldn't load routes</p>}
      {groups.filter((g) => g.list.length).map(({ title, list }) => (
        <div key={title} className="space-y-1">
          <h4 className={heading}>{title}</h4>
          {list.map((route) => <RouteRow key={route.id} route={route} />)}
        </div>
      ))}
    </div>
  )
}

function RouteRow({ route }: { route: Route }) {
  const isShown = useStore((s) => s.shownRoutes.includes(route.id))
  const { showRoute, lookAt, setRouteDraft } = useStore.getState()
  const remove = useRouteChange(routesApi.remove)
  const [isAsking, setIsAsking] = useState(false)
  const to = [...route.to, ...(route.is_public ? ['everyone on SkiTAK'] : [])].join(', ')
  const link = 'py-1 text-xs text-accent'
  return (
    <div className="bg-surface-raised rounded-lg px-3 py-2">
      <button
        className="w-full flex items-start gap-2 text-left"
        aria-pressed={isShown}
        title={isShown ? 'Hide from the map' : 'Show on the map'}
        onClick={() => {
          showRoute(route.id, !isShown)
          if (!isShown) lookAt(route.points)
        }}
      >
        <span
          className="mt-1 w-3 h-3 flex-shrink-0 rounded-full border-2"
          style={{ borderColor: routeColor(route.id), background: isShown ? routeColor(route.id) : undefined }}
        />
        <span className="min-w-0">
          <span className="block text-sm font-medium break-words">{route.name}</span>
          <span className="block text-xs text-gray-400">{describe(route.points)}</span>
          <span className="block text-xs text-gray-400">
            {route.own ? (to ? `Shared with ${to}` : 'Only you') : `From ${route.by}${to && ` to ${to}`}`}
          </span>
        </span>
      </button>
      {isShown && (
        <div className="flex gap-4 pl-5">
          <button className={link} onClick={() => exportGpx(route.name, route.points)}>Export</button>
          {route.own && (
            <button className={link} onClick={() => setRouteDraft({ ...route, isDrawing: false })}>Edit</button>
          )}
          {(route.own || route.is_public) && (
            <button
              className="py-1 text-xs text-accent-red"
              disabled={remove.isPending}
              onClick={() => (isAsking ? remove.mutate(route.id) : setIsAsking(true))}
            >
              {isAsking ? 'Delete for everyone?' : 'Delete'}
            </button>
          )}
        </div>
      )}
      {remove.isError && <p className="text-xs text-accent-red">That didn't delete. Please try again.</p>}
    </div>
  )
}

/** For a new route, or a change to one. Its line is on the map. */
function RouteForm({ choices }: { choices: Routes }) {
  const draft = useStore((s) => s.routeDraft)!
  const { setRouteDraft, moveRoutePoint, showRoute } = useStore.getState()
  const save = useRouteChange(routesApi.save)
  const [name, setName] = useState(draft.name)
  const [line, setLine] = useState(draft.points)
  const known = choices.routes.find((r) => r.id === draft.id)
  const [audience, setAudience] = useState<Audience>({
    is_public: known?.is_public ?? false, teams: known?.teams ?? [], people: known?.people ?? [],
  })
  const [isShared, setIsShared] = useState(audience.teams.length + audience.people.length > 0)

  useEffect(() => {
    let isCurrent = true
    setLine(draft.points)
    withHeights(draft.points).then((found) => isCurrent && setLine(found))
    return () => void (isCurrent = false)
  }, [draft.points])

  const who = audience.is_public ? 'public' : isShared ? 'some' : 'me'
  const toggle = <T,>(list: T[], item: T) =>
    list.includes(item) ? list.filter((i) => i !== item) : [...list, item]
  const some = who === 'some' ? audience : { teams: [], people: [] }
  const isReady = name.trim() && line.length > 1 && (who !== 'some' || some.teams.length + some.people.length > 0)

  function submit(e: React.FormEvent) {
    e.preventDefault()
    if (!isReady || save.isPending) return
    save.mutate({ id: draft.id, name: name.trim(), points: line, ...some, is_public: who === 'public' }, {
      onSuccess: () => {
        showRoute(draft.id, true)
        setRouteDraft(null)
      },
    })
  }

  const choice = 'flex items-center gap-2 py-1 text-sm'
  return (
    <form onSubmit={submit} className="p-3 space-y-4">
      {draft.isDrawing && (
        <div className="space-y-2">
          <p className="text-sm text-accent-amber">Click the map to add points. Drag a point to move it.</p>
          <button
            type="button"
            className={clsx(button, 'disabled:opacity-40')}
            disabled={!draft.points.length}
            onClick={() => moveRoutePoint(draft.points.length - 1, null)}
          >
            Undo last point
          </button>
        </div>
      )}
      {line.length > 1 && <p className="text-sm">{describe(line)}</p>}
      <label className="block space-y-1">
        <span className={heading}>Name</span>
        <input
          className="w-full bg-surface border border-surface-border rounded-lg px-2 py-1.5 text-sm"
          value={name}
          maxLength={MAX_NAME}
          onChange={(e) => setName(e.target.value)}
        />
      </label>
      <fieldset>
        <legend className={heading}>Who can see it</legend>
        {[['me', 'Only me'], ['some', 'People and teams I choose'], ['public', 'Public: everyone on SkiTAK']].map(([id, label]) => (
          <label key={id} className={choice}>
            <input
              type="radio"
              name="who"
              checked={who === id}
              onChange={() => {
                setAudience({ ...audience, is_public: id === 'public' })
                setIsShared(id === 'some')
              }}
            />
            {label}
          </label>
        ))}
      </fieldset>
      {who === 'some' && (
        <div>
          {choices.teams.map((t) => (
            <label key={t.id} className={choice}>
              <input
                type="checkbox"
                checked={audience.teams.includes(t.id)}
                onChange={() => setAudience({ ...audience, teams: toggle(audience.teams, t.id) })}
              />
              <span className="w-2.5 h-2.5 rounded-full" style={{ background: TEAM_COLORS[t.color] }} />
              {t.name}
            </label>
          ))}
          {choices.people.map((p) => (
            <label key={p.id} className={choice}>
              <input
                type="checkbox"
                checked={audience.people.includes(p.id)}
                onChange={() => setAudience({ ...audience, people: toggle(audience.people, p.id) })}
              />
              {p.name}
            </label>
          ))}
        </div>
      )}
      <div className="flex gap-2">
        <button className={mainButton} disabled={!isReady || save.isPending}>Save</button>
        <button type="button" className={button} onClick={() => setRouteDraft(null)}>Cancel</button>
      </div>
      {save.isError && <p className="text-xs text-accent-red">That didn't save. Please try again.</p>}
    </form>
  )
}
