/** A nearby model can take 30 minutes to load. Progress may renew this grace period, never the run limit. */
export const quietLimit = 35 * 60_000
export const runLimit = 6 * 60 * 60_000

type Scope = { until: number; waits: number }

/**
 * One anonymous scope per executing reply. Nothing about the Bot, conversation or driver leaves the host.
 * The queue and the durable job/task state are deliberately independent of power management.
 */
export class HostActivity {
  private scopes = new Set<Scope>()
  private timer?: NodeJS.Timeout
  private on = false
  private closed = false
  private elapsed = 0
  private wall = Date.now()

  constructor(private notify: (working: boolean) => void) {}

  /** Count time asleep too. Setting the clock back must never extend a hold by hours. */
  private time(minimum = 0) {
    const now = Date.now()
    this.elapsed = Math.max(minimum, this.elapsed + Math.max(0, now - this.wall))
    this.wall = now
    return this.elapsed
  }

  start(signal: AbortSignal) {
    if (this.closed || signal.aborted) return
    const start = this.time()
    const scope = { until: start + quietLimit, waits: 0 }
    this.scopes.add(scope)
    const end = () => {
      signal.removeEventListener('abort', end)
      if (this.scopes.delete(scope)) this.check()
    }
    signal.addEventListener('abort', end, { once: true })
    this.check()
    const progress = () => {
      if (scope.waits || !this.scopes.has(scope)) return
      const now = this.time()
      scope.until = Math.min(now + quietLimit, start + runLimit)
      // Leave the current timer in place while streaming. It will check the new deadline.
      if (!this.on && scope.until > now) this.check()
    }
    return {
      end,
      progress,
      wait: () => {
        scope.waits++
        this.check()
        return () => {
          scope.waits--
          if (!scope.waits) progress()
        }
      },
    }
  }

  /** Reconcile after a clock jump during sleep, or when the set of live replies changes. */
  check(minimum = 0) {
    clearTimeout(this.timer)
    const now = this.time(minimum)
    let until = now
    for (const scope of this.scopes) if (!scope.waits) until = Math.max(until, scope.until)
    const on = until > now
    if (on) {
      this.timer = setTimeout(() => this.check(until), until - now)
      this.timer.unref?.()
    }
    if (on !== this.on) {
      this.on = on
      this.notify(on)
    }
  }

  close() {
    this.closed = true
    this.scopes.clear()
    this.check()
  }
}
