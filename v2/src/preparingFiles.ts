import { create } from 'zustand'
import { gatewayScope } from './sessionReads'
import { addFiles, canEditDraft, draftNow, get, toast, useHQ } from './store'
import { uiText } from './shared/localization'
import type { Attachment } from './shared/types'

type Batch = { id: string; names: string[]; cancel: () => void }
export const usePreparingFiles = create<Partial<Record<string, Batch[]>>>(() => ({}))
export const preparingFiles = (key: string) => !!usePreparingFiles.getState()[key]?.length

// Reserve this draft before reading even the first byte. A delayed read is
// never a reason to submit automatically or to attach to a replacement draft.
export async function prepareFiles(
  key: string,
  files: File[],
  read: (file: File, signal: AbortSignal) => Promise<Attachment>,
) {
  const state = get()
  const origin = state.threads[key]
  if (!files.length || !origin || !canEditDraft(state.host, origin)) return
  const scope = gatewayScope(state.host, state.gatewayTabs?.id)
  const controller = new AbortController()
  const { signal } = controller
  const batch: Batch = { id: crypto.randomUUID(), names: files.map((file) => file.name), cancel: finish }
  const release = useHQ.subscribe((now, previous) => {
    const before = previous.threads[key]
    const moved = draftNow(key)
    // HQ put this draft in the Bot's last project meanwhile. Its files go along.
    if (moved !== key && now.key === moved) {
      const from = key
      key = moved
      usePreparingFiles.setState((pending) => {
        const next = { ...pending, [moved]: [...(pending[moved] ?? []), batch] }
        const others = pending[from]?.filter((item) => item !== batch)
        if (others?.length) next[from] = others
        else delete next[from]
        return next
      }, true)
    }
    const target = now.threads[key]
    if (
      !target || !canEditDraft(now.host, target) || target.archived ||
      target.profile !== origin.profile || target.sid !== origin.sid ||
      (before?.draft && !target.draft) ||
      (now.key !== key && now.reply?.key !== key) ||
      gatewayScope(now.host, now.gatewayTabs?.id) !== scope
    ) {
      finish()
      toast(uiText('The chat changed. Attach the file again.'))
    }
  })
  function finish() {
    if (signal.aborted) return
    controller.abort()
    release()
    usePreparingFiles.setState((pending) => {
      const next = { ...pending }
      const others = pending[key]?.filter((item) => item !== batch)
      if (others?.length) next[key] = others
      else delete next[key]
      return next
    }, true)
  }
  usePreparingFiles.setState((pending) => ({ [key]: [...(pending[key] ?? []), batch] }))
  try {
    const staged = await Promise.all(files.map((file) => read(file, signal)))
    if (!signal.aborted) await addFiles(staged, key)
  } catch (error) {
    if (!signal.aborted) toast(error)
  } finally {
    finish()
  }
}
