import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { sharedApi } from '@/api/shared'

export function useShared() {
  return useQuery({ queryKey: ['shared'], queryFn: sharedApi.list, refetchInterval: 5_000 })
}

export function useSharedChange<T>(change: (value: T) => Promise<unknown>) {
  const client = useQueryClient()
  return useMutation({
    mutationFn: change,
    onSuccess: () => client.invalidateQueries({ queryKey: ['shared'] }),
  })
}
