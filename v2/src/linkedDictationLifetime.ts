// Navigation may discard an embedded take, but must not bypass the ordinary
// composer/memo recording guard. A released or replaced take cannot cancel its successor.
let active: { cancel: () => void } | undefined
export function retainLinkedDictation(cancel: () => void) {
  const take = { cancel }
  active = take
  return () => { if (active === take) active = undefined }
}
export function cancelLinkedDictation() {
  const take = active
  if (!take) return false
  active = undefined
  take.cancel()
  return true
}
