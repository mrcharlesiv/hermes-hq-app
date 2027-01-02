// Main supplies the account; neither a renderer request nor a Bot label can
// choose it. Keep the release owner digest (including the Bot generation) too.
export type DeliveryOwner = { gateway: string; account: string; adopt: boolean }
export type DeliveryAddress = {
  gateway: string; account: string; profile: string; submission: string
  conversation: string
}
type Entry = {
  id: string; profile: string; owner: string; text: string; time: number
  address?: DeliveryAddress
}
export function readable(row: Entry) {
  return !!row && typeof row.profile === 'string' && !!row.profile &&
    typeof row.owner === 'string' && !!row.owner && typeof row.id === 'string' && !!row.id &&
    typeof row.text === 'string' && Number.isFinite(row.time)
}
export function belongs(scope: DeliveryOwner | undefined, row: Entry) {
  if (!scope) return true
  const a = row.address
  if (a === undefined) return scope.adopt
  return !!a && a.gateway === scope.gateway && a.account === scope.account &&
    a.profile === row.profile && a.submission === row.id && typeof a.conversation === 'string'
}
// There is only one copy. A rollback can move a draft to a session without
// knowing this field, so the verified release route remains authoritative.
export function address(scope: DeliveryOwner | undefined, row: Pick<Entry, 'id' | 'profile'>, conversation: string) {
  if (!scope) return
  return { gateway: scope.gateway, account: scope.account, profile: row.profile, submission: row.id, conversation }
}
export const submission = (profile: string, id: string) => JSON.stringify([profile, id])
