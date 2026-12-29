import { useHQ, update, loadChat } from './store'
import type { Thread } from './shared/types'

/** An interrupt receipt is not a terminal event. Re-read the execution
 * snapshot serially, never letting a delayed receipt stop the next turn. */
export function followStop(key: string, before: Thread, admission?: string) {
  const { generation, epoch, sid } = before
  let stop: NonNullable<Thread['stopping']> = { generation, admission }
  const same = () => {
    const t = useHQ.getState().threads[key]
    return t?.running && t.sid === sid && t.generation === generation && t.epoch === epoch ? t : undefined
  }
  if (!same()) return
  update(key, { stopping: stop, activity: 'Stopping…' })
  const start = Date.now()
  const probe = async (delay: number) => {
    if (same()?.stopping !== stop) return
    await loadChat(key, true)
    const current = same()
    if (!current || current.stopping !== stop) return
    if (!stop.retry && Date.now() - start >= 5000 && !current.error && !current.cachedAt && !current.loading) {
      stop = { ...stop, retry: true }
      update(key, { stopping: stop, activity: 'Still working' })
    }
    if (delay < 24000) window.setTimeout(() => void probe(delay * 2), delay * 2)
  }
  window.setTimeout(() => void probe(1500), 1500)
}
