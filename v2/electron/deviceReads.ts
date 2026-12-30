import type { GatewayMarker, GatewayPresence } from '../src/shared/gateways'

export type DeviceRead = { account: string; profile: string; sid: string; through: number; at: number; main?: boolean; reply?: string }
type File = { read(): unknown; save(rows: DeviceRead[]): void }
const key = (r: Pick<DeviceRead, 'account' | 'profile' | 'sid'>) => JSON.stringify([r.account, r.profile, r.sid])
/** This Mac's reads. No words, credentials or transport generation on disk. */
export class DeviceReads {
  private rows?: Map<string, DeviceRead>
  private activity = new Map<string, { at: number; main: boolean; reply?: string }>()
  observe(account: string, profile: string, sid: string, at: number, main: boolean, reply?: string) {
    const id = key({ account, profile, sid }), old = this.activity.get(id)
    if (!old || old.at <= at) this.activity.set(id, { at, main, reply })
    while (this.activity.size > 2000) this.activity.delete(this.activity.keys().next().value!)
  }
  constructor(private file: File) {}
  private all() {
    if (!this.rows) {
      let saved: unknown
      try { saved = this.file.read() } catch { return new Map<string, DeviceRead>() }
      this.rows = new Map((Array.isArray(saved) ? saved : []).filter((r): r is DeviceRead =>
        r && ['account', 'profile', 'sid'].every(k => typeof r[k] === 'string' && r[k].length > 0) &&
        Number.isFinite(r.through) && r.through > 0 && Number.isFinite(r.at) && r.at > 0)
        .slice(-2000).map(r => [key(r), r]))
    }
    return this.rows
  }
  get(account: string, profile: string, sid: string | undefined) {
    return sid ? this.all().get(key({ account, profile, sid })) : undefined
  }
  note(read: DeviceRead) {
    const rows = new Map(this.all()), id = key(read), old = rows.get(id)
    if (old && old.through >= read.through && old.at >= read.at) return
    rows.delete(id)
    rows.set(id, { ...read, through: Math.max(old?.through ?? 0, read.through), at: Math.max(old?.at ?? 0, read.at) })
    while (rows.size > 2000) rows.delete(rows.keys().next().value!)
    this.file.save([...rows.values()])
    this.rows = rows
  }
  covers(account: string, profile: string, sid: string, at: number) {
    const read = this.get(account, profile, sid)
    return !!read && at > 0 && at <= read.through
  }
  /** Main-chat state only: a genuine unread side chat must keep the Bot's dot. */
  project(account: string, value: GatewayPresence, markers: ReadonlyMap<string, GatewayMarker>) {
    const sideReplies = new Map<string, string[]>()
    for (const [id, value] of this.activity) {
      if (value.main) continue
      const [owner, profile, sid] = JSON.parse(id) as string[]
      const receipt = owner === account ? this.get(account, profile, sid) : undefined
      if (!receipt || value.at <= receipt.through || (value.reply && value.reply === receipt.reply)) continue
      const sides = sideReplies.get(profile) ?? []
      sides.push(sid); sideReplies.set(profile, sides)
    }
    return { ...value, bots: value.bots.map(bot => {
      const marker = markers.get(bot.profile), read = this.get(account, bot.profile, marker?.session)
      if (!marker) return bot
      const observed = marker.session && this.activity.get(key({ account, profile: bot.profile, sid: marker.session }))
      const activity = Math.max(marker.activity ?? 0, observed && observed.main ? observed.at : 0)
      const reply = observed && observed.main && observed.at >= (marker.activity ?? 0) ? observed.reply : marker.reply
      const conflict = observed && observed.at === marker.activity && observed.reply && marker.reply && observed.reply !== marker.reply
      const sameReply = !conflict && !!read?.reply && read.reply === reply
      const changedReply = !!read?.reply && !!reply && read.reply !== reply && activity >= read.through
      const mainRead = read && read.main !== false && !conflict && !changedReply && (marker.manualAt ?? 0) <= read.at && (sameReply || activity <= read.through)
      // Its own window may have read on since this receipt: an old receipt never undoes that.
      // A reply that window hasn't got yet isn't read there, whatever its clock says.
      const readThere = !marker.unread && !conflict && activity <= marker.through + 1000 && (!marker.reply || marker.reply === reply)
      const newer = !!read && read.main !== false && !sameReply && !readThere && (!!conflict || changedReply || activity > read.through)
      const before = [...new Set([...(bot.unreadChats ?? marker.sides?.map(s => s.sid) ?? []), ...(sideReplies.get(bot.profile) ?? [])])]
      const remaining = before.filter(sid => {
        const side = marker.sides?.find(s => s.sid === sid), receipt = this.get(account, bot.profile, sid)
        const seen = this.activity.get(key({ account, profile: bot.profile, sid }))
        const same = !!receipt?.reply && receipt.reply === ((seen?.at ?? 0) >= (side?.activity ?? 0) ? seen?.reply ?? side?.reply : side?.reply)
        return !side || !receipt || receipt.main !== false || (side.manualAt ?? 0) > receipt.at ||
          (!same && (side.at > receipt.at || Math.max(side.activity ?? 0, seen?.at ?? 0) > receipt.through))
      })
      if (!mainRead && !newer && remaining.length === before.length && remaining.length === (bot.unreadChats?.length ?? 0)) return bot
      const unread = newer || (marker.unread && !mainRead) || remaining.length > 0
      return { ...bot, unreadChats: remaining, marked: unread, unread: !bot.muted && unread ? 1 : 0 }
    }) }
  }
}
