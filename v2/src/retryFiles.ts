import type { Attachment, Message, Outgoing } from './shared/types'
import { discardFailed, get, update } from './store'

export const retries = new Map<string, Outgoing>()
/** A queued send or a message that never reached secure storage has no saved copy to compare. */
export const journaledUploads = new Set<string>()
const removing = new Set<string>()

export function sameRetryFiles(visible: Attachment[] = [], saved: Attachment[] = []) {
  return (
    visible.length === saved.length &&
    visible.every((file, i) => file.id === saved[i].id && file.name === saved[i].name)
  )
}

export function restoreRetry(payload: Outgoing) {
  const previous = retries.get(payload.id)
  // A review can already be on its way when Remove is pressed. A retry can
  // lose files but never gain any. Editing in the composer creates a new ID.
  if (removing.has(payload.id)) return false
  if (
    previous &&
    (previous.profile !== payload.profile ||
      (previous.sid && previous.sid !== payload.sid) ||
      previous.text !== payload.text ||
      payload.files.length > previous.files.length ||
      payload.files.some((file) => !file.missing && !previous.files.some((f) => f.id === file.id)))
  )
    return false
  if (payload.files.length) journaledUploads.add(payload.id)
  retries.set(payload.id, payload)
  return true
}

/** Change the bubble and Retry together, only after the encrypted copy has changed. */
export async function removeFailedFile(id: string, key: string, file: string) {
  const payload = retries.get(id)
  const thread = get().threads[key]
  const row = thread?.rows.find((m) => m.id === id)
  if (
    !payload ||
    row?.delivery !== 'failed' ||
    removing.has(id) ||
    payload.profile !== thread.profile ||
    (payload.sid && payload.sid !== thread.sid) ||
    !payload.files.some((f) => f.id === file) ||
    !sameRetryFiles(row.files, payload.files)
  )
    return

  const { profile, sid } = payload
  function show(attachmentEdit: Message['attachmentEdit']) {
    update(key, (t) => {
      if (t.profile !== profile || t.sid !== thread.sid) return t
      const rows = t.rows.map((m) => {
        if (m.id !== id || m.delivery !== 'failed') return m
        return {
          ...m,
          attachmentEdit,
          files: attachmentEdit ? m.files : m.files?.filter((f) => f.id !== file),
        }
      })
      return { ...t, rows }
    })
  }
  removing.add(id)
  show('saving')
  try {
    await window.hq.call('recoveryRemoveFile', { profile, sid, id, file, files: payload.files.map((f) => f.id) })
    if (retries.get(id) !== payload) return
    const files = payload.files.filter((f) => f.id !== file)
    if (!files.length && !payload.text.trim()) return discardFailed(id, key, true)
    journaledUploads.add(id)
    retries.set(id, { ...payload, files })
    show(undefined)
  } catch {
    if (retries.get(id) === payload) show('failed')
  } finally {
    removing.delete(id)
  }
}
