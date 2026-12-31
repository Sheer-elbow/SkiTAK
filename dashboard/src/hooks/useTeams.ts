import { useEffect } from 'react'
import { useQuery } from '@tanstack/react-query'
import { getRunningSession } from '@/api'
import { teamsApi } from '@/api/teams'
import { useStore } from '@/store'

export function useSavedTeams() {
  return useQuery({ queryKey: ['saved-teams'], queryFn: teamsApi.list, refetchInterval: 15_000 })
}

/**
 * Keep the store's running session and lasting teams fresh on every page, so
 * people on the map have the right team name and colour. This also adopts a
 * running session after a page refresh or on a second device.
 */
export function useTeamsSync() {
  const setActiveSession = useStore((s) => s.setActiveSession)
  const setSavedTeams = useStore((s) => s.setSavedTeams)

  const { data: runningSession } = useQuery({
    queryKey: ['running-session'],
    queryFn: getRunningSession,
    refetchInterval: 15_000,
  })
  useEffect(() => {
    if (runningSession !== undefined) setActiveSession(runningSession)
  }, [runningSession])

  const { data: savedTeams } = useSavedTeams()
  useEffect(() => {
    if (savedTeams) setSavedTeams(savedTeams)
  }, [savedTeams])
}
