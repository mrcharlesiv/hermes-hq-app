import type { AwakeLevel, AwakeRequest } from '../src/shared/keepAwake'

type Kind = 'prevent-display-sleep' | 'prevent-app-suspension'
export type Blocker = { start(kind: Kind): number; stop(id: number): unknown }
const kinds = { display: 'prevent-display-sleep', app: 'prevent-app-suspension' } as const
const reasons = ['screen', 'reply', 'voice', 'note', 'microphone']
/** The longest one running reply keeps the display on, as on iPhone. */
export const replyCap = 600_000

/** Counts who needs this Mac awake and asks the system once for each kind, only while someone does. */
export class KeepAwake {
  private holds = new Map<string, { level: AwakeLevel; timer?: NodeJS.Timeout }>()
  private blocks: Partial<Record<AwakeLevel, number>> = {}
  private away = false
  private closed = false
  private retry?: NodeJS.Timeout
  constructor(private blocker: Blocker) {}
  hold(owner: string, level: AwakeLevel, cap?: number) {
    if (this.closed) return
    const held = this.holds.get(owner)
    if (held) clearTimeout(held.timer)
    const timer = cap ? setTimeout(() => this.release(owner), cap) : undefined
    timer?.unref?.()
    this.holds.set(owner, { level, timer })
    this.apply()
  }
  release(owner: string) {
    clearTimeout(this.holds.get(owner)?.timer)
    if (this.holds.delete(owner)) this.apply()
  }
  /** Everything one window asked for, when it closes, reloads or stops responding. */
  releaseAll(prefix: string) {
    for (const owner of [...this.holds.keys()]) if (owner.startsWith(prefix)) this.release(owner)
  }
  /** A locked Mac may turn its display off. A hold still wanted comes back after the unlock. */
  locked(away: boolean) {
    this.away = away
    this.apply()
  }
  /** The renderer is not trusted: only a known reason with a random token can hold anything. */
  request(prefix: string, { token, reason, level }: AwakeRequest) {
    if (
      typeof token !== 'string' ||
      !/^[0-9a-f-]{36}$/.test(token) ||
      !reasons.includes(reason) ||
      (level !== undefined && !Object.hasOwn(kinds, level))
    )
      throw Error('Invalid activity.')
    const owner = prefix + token
    if (!level) return this.release(owner)
    if (
      !this.holds.has(owner) &&
      [...this.holds.keys()].filter((name) => name.startsWith(prefix)).length >= 32
    )
      throw Error('Invalid activity.')
    this.hold(owner, level, reason === 'reply' ? replyCap : undefined)
  }
  /** Confirmed shutdown only. No pending window or driver event can create a new hold. */
  close() {
    this.closed = true
    clearTimeout(this.retry)
    this.retry = undefined
    for (const hold of this.holds.values()) clearTimeout(hold.timer)
    this.holds.clear()
    this.apply()
  }
  private apply(retry = true) {
    const levels = new Set([...this.holds.values()].map((hold) => hold.level))
    for (const level of ['display', 'app'] as const) {
      const wanted = levels.has(level) && !(level === 'display' && this.away)
      const block = this.blocks[level]
      try {
        if (wanted && block === undefined) this.blocks[level] = this.blocker.start(kinds[level])
        else if (!wanted && block !== undefined) {
          this.blocker.stop(block)
          delete this.blocks[level]
        }
      } catch {
        // An unavailable power API must never break work or teardown. Retry once against current owners.
        if (retry && !this.retry) {
          this.retry = setTimeout(() => {
            this.retry = undefined
            this.apply(false)
          }, 1000)
          this.retry.unref?.()
        }
      }
    }
  }
}

/** The host supplies liveness, including work with no window. Only this owner spends the shared Bot battery budget. */
export class WorkAwake {
  private on = false
  private suspended = false
  private closed = false
  private batteryUntil?: number
  private poll?: NodeJS.Timeout
  constructor(
    private awake: Pick<KeepAwake, 'hold' | 'release'>,
    private owner: string,
    private onBattery: () => boolean,
  ) {}

  working(on: boolean) {
    if (this.closed || on === this.on) return
    this.on = on
    if (!on) this.batteryUntil = undefined
    this.apply()
  }

  /** A suspend isn't new work. Time asleep still counts towards the battery limit. */
  suspend(asleep: boolean) {
    if (this.suspended === asleep) return
    this.suspended = asleep
    this.apply()
  }

  close() {
    this.working(false)
    this.closed = true
  }

  powerChanged(refresh = false) {
    if (!this.on || this.suspended) return
    let battery = true
    try {
      battery = this.onBattery()
    } catch {
      // When the OS cannot tell us, use the shorter limit.
    }
    if (!refresh && battery === (this.batteryUntil !== undefined)) return
    if (battery) {
      this.batteryUntil ??= Date.now() + replyCap
      const left = Math.min(replyCap, this.batteryUntil - Date.now())
      if (left > 0) this.awake.hold(this.owner, 'app', left)
      else this.awake.release(this.owner)
    } else {
      this.batteryUntil = undefined
      this.awake.hold(this.owner, 'app')
    }
  }

  private apply() {
    clearInterval(this.poll)
    if (!this.on || this.suspended) return this.awake.release(this.owner)
    this.powerChanged(true)
    // Electron does not deliver power-source events on every desktop. Check locally only during work.
    this.poll = setInterval(() => this.powerChanged(), 60_000)
    this.poll.unref?.()
  }
}
