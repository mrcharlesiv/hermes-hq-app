import { useHQ } from '../store'
import { usageDirection, usageDirectionKey } from '../shared/usageDirection'

export function useUsageDirection() {
  return useHQ((s) => usageDirection(s.prefs.appearance[usageDirectionKey]))
}
