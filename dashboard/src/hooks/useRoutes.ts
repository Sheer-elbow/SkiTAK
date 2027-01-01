import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { routesApi } from '@/api/routes'

export function useRoutes() {
  return useQuery({ queryKey: ['routes'], queryFn: routesApi.list, refetchInterval: 15_000 })
}

export function useRouteChange<T>(change: (value: T) => Promise<unknown>) {
  const client = useQueryClient()
  return useMutation({
    mutationFn: change,
    onSuccess: () => client.invalidateQueries({ queryKey: ['routes'] }),
  })
}
