import { useEffect, useRef, useState } from 'react'
import { format } from 'date-fns'
import clsx from 'clsx'
import { sharedApi } from '@/api/shared'
import { useShared, useSharedChange } from '@/hooks/useShared'
import { useStore } from '@/store'

const field = 'min-w-0 bg-surface border border-surface-border rounded-lg px-2 py-1.5 text-sm'

/** Chat with teams and people, and naming a point that is about to be shared. */
export function ChatPanel() {
  const { data, isError } = useShared()
  const send = useSharedChange(sharedApi.send)
  const newPoint = useStore((s) => s.newPoint)
  const setNewPoint = useStore((s) => s.setNewPoint)
  const [to, setTo] = useState<string | null>(null)
  const [text, setText] = useState('')
  const [icon, setIcon] = useState('')
  const end = useRef<HTMLDivElement>(null)
  const input = useRef<HTMLInputElement>(null)

  const teams = data?.teams ?? []
  const people = data?.people ?? []
  const messages = data?.items.filter((i) => i.kind === 'chat') ?? []
  const chosen = [...teams, ...people].find((c) => c.id === to) ?? teams[0]
  const place = newPoint === 'choosing' ? null : newPoint

  useEffect(() => {
    end.current?.scrollIntoView({ block: 'nearest' })
  }, [messages.length])
  useEffect(() => () => setNewPoint(null), [])

  function submit(e: React.FormEvent) {
    e.preventDefault()
    const words = text.trim()
    if (!words || !chosen || send.isPending) return
    send.mutate(
      { to: chosen.id, ...(place ? { name: words, ...place, icon } : { text: words }) },
      {
        onSuccess: () => {
          setText('')
          setIcon('')
          setNewPoint(null)
        },
      },
    )
  }

  return (
    <div className="flex flex-col h-full">
      <div className="flex-1 min-h-0 overflow-y-auto overscroll-contain px-3 py-2 space-y-2">
        {messages.length === 0 && (
          <p className="py-6 text-center text-gray-500 text-sm">
            {isError ? "Couldn't load messages" : 'No messages in the last 7 days'}
          </p>
        )}
        {messages.map((m) => (
          <div key={m.uid} className={clsx('flex flex-col', m.own && 'items-end')}>
            <div className="text-xs text-gray-400 mb-0.5">
              <span className="font-medium text-gray-200">{m.own ? 'You' : m.sender}</span>
              {m.to.length > 0 && ` to ${m.to.join(', ')}`} · {format(new Date(m.sent_at), 'EEE HH:mm')}
            </div>
            <div
              className={clsx(
                'max-w-[85%] px-3 py-2 rounded-lg text-sm whitespace-pre-wrap break-words',
                m.own ? 'bg-accent text-white rounded-tr-sm' : 'bg-surface-raised text-gray-100 rounded-tl-sm',
              )}
            >
              {m.text}
            </div>
            {people.some((p) => p.id === m.sender_id) && (
              <button
                onClick={() => {
                  setTo(m.sender_id)
                  input.current?.focus()
                }}
                className="self-start text-xs text-accent py-1"
              >
                Reply to {m.sender} only
              </button>
            )}
          </div>
        ))}
        <div ref={end} />
      </div>

      <form onSubmit={submit} className="flex-shrink-0 border-t border-surface-border p-2 space-y-2">
        <div className="flex gap-2">
          <select
            aria-label="Send to"
            className={clsx(field, 'flex-1')}
            value={chosen?.id ?? ''}
            onChange={(e) => setTo(e.target.value)}
          >
            {teams.map((t) => (
              <option key={t.id} value={t.id}>To: {t.name}</option>
            ))}
            <optgroup label="One person">
              {people.map((p) => (
                <option key={p.id} value={p.id}>To: {p.name}</option>
              ))}
            </optgroup>
          </select>
          <button
            type="button"
            onClick={() => setNewPoint(newPoint ? null : 'choosing')}
            className="px-2 rounded-lg text-xs font-medium border border-surface-border text-gray-200"
          >
            {newPoint ? 'Cancel point' : '📍 Add point'}
          </button>
        </div>
        {newPoint === 'choosing' ? (
          <p className="text-sm text-accent-amber">Click the map where the point should go.</p>
        ) : (
          <>
            {place && (
              <div className="flex flex-wrap gap-2">
                {[{ path: '', name: 'Spot' }, ...(data?.icons ?? [])].map(({ path, name }) => (
                  <button
                    key={path}
                    type="button"
                    title={name}
                    aria-label={name}
                    aria-pressed={icon === path}
                    onClick={() => setIcon(path)}
                    className={clsx(
                      'w-9 h-9 rounded-lg border flex items-center justify-center',
                      icon === path ? 'border-accent bg-accent/30' : 'border-surface-border',
                    )}
                  >
                    {path ? (
                      <img src={sharedApi.iconUrl(path)} alt="" className="w-6 h-6" />
                    ) : (
                      <span className="w-4 h-4 rounded-full bg-yellow-300 border-2 border-white" />
                    )}
                  </button>
                ))}
              </div>
            )}
            <div className="flex gap-2">
              <input
                ref={input}
                key={place ? 'point' : 'message'}
                autoFocus={!!place}
                aria-label={place ? 'Name of the point' : 'Message'}
                placeholder={place ? 'Name the point, such as Lunch' : 'Message'}
                maxLength={place ? 64 : 250}
                className={clsx(field, 'flex-1')}
                value={text}
                onChange={(e) => setText(e.target.value)}
              />
              <button
                disabled={!text.trim() || !chosen || send.isPending}
                className="px-3 rounded-lg text-sm font-medium bg-accent text-white disabled:opacity-40"
              >
                {place ? 'Share' : 'Send'}
              </button>
            </div>
          </>
        )}
        {send.isError && <p className="text-xs text-accent-red">That didn't send. Please try again.</p>}
      </form>
    </div>
  )
}
