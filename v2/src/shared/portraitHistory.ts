import type { Bot } from './types'

// Keep an extra reference only for incomplete rosters. A server
// that omits has_avatar gives no evidence either way. A local write wins
// immediately and invalidates reads started before it.
export class PortraitHistory {
  private doubted = new Set<string>()
  private missing = new Map<string, string>()
  private writes = new Map<string, number>()
  private gateway?: string
  private clock = 0

  begin(gateway?: string) {
    if (gateway !== this.gateway) {
      this.gateway = gateway
      this.missing.clear()
      this.doubted.clear()
      this.writes.clear()
      this.clock++
    }
    return this.clock
  }

  written(id: string) {
    this.writes.set(id, ++this.clock)
    this.doubted.delete(id)
    this.missing.delete(id)
  }

  changed(id: string, since: number) {
    return (this.writes.get(id) ?? 0) > since
  }

  roster(previous: Bot[], rows: Bot[], since: number, complete = true) {
    const old = new Map(previous.map((bot) => [bot.id, bot]))
    const seen = new Set(rows.map((bot) => bot.id))
    for (const [id, bot] of old) {
      if (bot.members || seen.has(id) || this.changed(id, since)) continue
      // A complete membership loss is not a negative avatar probe. It
      // retires outstanding fetches even when the image hasn't decoded yet.
      if (complete) this.written(id)
      else if (bot.image) this.missing.set(id, bot.image)
    }
    if (complete) for (const id of this.missing.keys()) {
      if (!seen.has(id)) this.written(id)
    }
    return rows.map((row) => {
      const current = old.get(row.id)
      if (
        current &&
        (this.changed(row.id, since) ||
          current.pendingSave ||
          (row.headRevision ?? 0) < (current.headRevision ?? 0))
      )
        return current
      const image = current?.image ?? this.missing.get(row.id)
      this.missing.delete(row.id)
      if (row.hasAvatar || row.avatarRevision || row.image) {
        this.doubted.delete(row.id)
        // A revision change can precede the new asset. Keep the last real
        // photo while fetching the replacement or retrying a failed read.
        return image && !row.image ? { ...row, image, photo: true } : row
      }
      if (!image || (row.hasAvatar === false && !this.keep(row.id))) return row
      return { ...row, image, photo: true, avatarChecked: true }
    })
  }

  private keep(id: string) {
    if (this.doubted.delete(id)) return false
    this.doubted.add(id)
    return true
  }
}

export const portraitRetryDelays = [2000, 10000, 30000] as const
