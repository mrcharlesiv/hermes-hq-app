// Reads only. Never retry (or turn a submitted prompt into a failed send).
// Opening a Bot can create its first client synchronously. Capture that lease
// too, without dialing a client just to ask for its incarnation.
export async function chatRead<T>(
  current: () => boolean,
  connection: () => number | undefined,
  read: () => Promise<T>,
) {
  const changed = () => Error('This gateway changed. Refresh and try again.')
  if (!current()) throw changed()
  const before = connection()
  const pending = read()
  const lease = before ?? connection()
  const result = await pending
  if (!current() || (lease !== undefined && lease !== connection())) throw changed()
  return result
}
