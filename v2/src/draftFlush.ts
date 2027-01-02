// A localStorage write is visible immediately, but Chromium can hold it for
// several seconds before committing it. Flush after a pause, and occasionally
// during uninterrupted typing. No message content crosses this IPC boundary.
export function draftFlush(commit: () => void) {
  let idle: ReturnType<typeof setTimeout> | undefined
  let limit: ReturnType<typeof setTimeout> | undefined
  function flush() {
    if (limit === undefined) return
    clearTimeout(idle)
    clearTimeout(limit)
    idle = limit = undefined
    commit()
  }
  return {
    changed() {
      clearTimeout(idle)
      idle = setTimeout(flush, 150)
      limit ??= setTimeout(flush, 1000)
    },
    flush,
  }
}

export const draftWrites = draftFlush(() => {
  // Local storage remains the source of truth even if the window is closing.
  if (typeof window !== 'undefined') void window.hq?.call?.('flushDrafts', undefined)?.catch(() => {})
})
