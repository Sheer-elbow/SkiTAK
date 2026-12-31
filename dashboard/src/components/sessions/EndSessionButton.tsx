import { useMutation, useQueryClient } from '@tanstack/react-query'
import { endSession } from '@/api'
import { useStore } from '@/store'

export function EndSessionButton({ session }: { session: { id: string; name: string } }) {
  const queryClient = useQueryClient()
  const end = useMutation({
    mutationFn: () => endSession(session.id),
    onSuccess: () => {
      const { activeSession, setActiveSession } = useStore.getState()
      if (activeSession?.id === session.id) setActiveSession(null)
      queryClient.invalidateQueries({ queryKey: ['running-session'] })
      queryClient.invalidateQueries({ queryKey: ['sessions'] })
    },
  })

  function handleClick() {
    if (confirm(
      `End "${session.name}"? Recording stops, and phones that joined with this session's invite links lose access.`,
    )) end.mutate()
  }

  return (
    <button
      onClick={handleClick}
      disabled={end.isPending}
      className="self-end sm:self-center flex-shrink-0 rounded-lg border border-accent-red px-3 py-1.5 text-xs font-medium text-accent-red hover:bg-accent-red/10 disabled:opacity-50"
    >
      {end.isPending ? 'Ending…' : end.isError ? 'Not ended, try again' : 'End session'}
    </button>
  )
}
