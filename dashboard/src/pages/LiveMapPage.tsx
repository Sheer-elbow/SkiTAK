import { useState } from 'react'
import { useSearchParams } from 'react-router-dom'
import { LiveMap } from '@/components/map/LiveMap'
import { ClientList } from '@/components/sidebar/ClientList'
import { ChatPanel } from '@/components/chat/ChatPanel'
import { RoutesPanel } from '@/components/routes/RoutesPanel'
import { SessionPanel } from '@/components/sessions/SessionPanel'
import { useStore } from '@/store'
import clsx from 'clsx'

type Tab = 'clients' | 'chat' | 'session' | 'routes'

export function LiveMapPage() {
  // The Sessions page links here with ?tab=session
  const [params] = useSearchParams()
  const [tab, setTab] = useState<Tab>(params.get('tab') === 'session' ? 'session' : 'clients')
  const clients = useStore((s) => s.clients)
  const onlineCount = Object.values(clients).filter((c) => c.isOnline).length

  return (
    <div className="flex flex-col-reverse sm:flex-row h-full">
      {/* Sidebar — sits below the map on a phone */}
      <div className="h-[45%] sm:h-auto sm:w-72 flex-shrink-0 flex flex-col border-t sm:border-t-0 sm:border-r border-surface-border">
        <div className="flex border-b border-surface-border">
          {([
            { id: 'clients' as Tab, label: 'Tracking' },
            { id: 'chat'    as Tab, label: 'Chat' },
            { id: 'session' as Tab, label: 'Session' },
            { id: 'routes'  as Tab, label: 'Routes' },
          ] as const).map(({ id, label }) => (
            <button
              key={id}
              onClick={() => setTab(id)}
              className={clsx(
                'flex-1 py-2 text-xs font-medium transition-colors',
                tab === id
                  ? 'text-white border-b-2 border-accent -mb-px'
                  : 'text-gray-400 hover:text-gray-200',
              )}
            >
              {label}
              {id === 'clients' && onlineCount > 0 && (
                <span className="ml-1 text-accent-green font-mono">{onlineCount}</span>
              )}
            </button>
          ))}
        </div>

        <div className="flex-1 min-h-0 overflow-y-auto overscroll-contain">
          {tab === 'clients' && <ClientList />}
          {tab === 'chat'    && <ChatPanel />}
          {tab === 'session' && <SessionPanel />}
          {tab === 'routes'  && <RoutesPanel />}
        </div>
      </div>

      {/* Map */}
      <div className="flex-1 min-h-0 relative">
        <LiveMap />
      </div>
    </div>
  )
}
