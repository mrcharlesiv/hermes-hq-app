// One instance per operation. The resolver lives in main and returns only a
// saved, connected owner with that operation's grants. Never accept a client,
// credential, method or path from a renderer. No settled data is cached here.
export type ReadOwner<T> = {
  id: string
  incarnation: string
  permits(profile: string): boolean
  read(current: () => boolean): Promise<T>
}

const unavailable = 'This gateway changed. Refresh and try again.'

export class OwnerReads<T> {
  private flights = new Map<string, Promise<T>>()
  private waiting: (() => void)[] = []
  private active = 0

  constructor(private resolve: (id: string) => ReadOwner<T> | undefined) {}

  async read(id: string, profiles: string[], allowed: () => boolean = () => true) {
    const owner = this.resolve(id)
    if (
      !owner ||
      owner.id !== id ||
      !allowed() ||
      !profiles.length ||
      !profiles.every((p) => owner.permits(p))
    )
      throw Error(unavailable)
    const current = () => {
      const next = this.resolve(id)
      return (
        allowed() &&
        next?.id === id &&
        next.incarnation === owner.incarnation &&
        profiles.every((p) => next.permits(p))
      )
    }
    const key = JSON.stringify([id, owner.incarnation])
    let flight = this.flights.get(key)
    if (!flight) {
      if (this.waiting.length >= 32) throw Error(unavailable)
      flight = this.run(owner, current).finally(() => this.flights.delete(key))
      this.flights.set(key, flight)
    }
    const value = await flight
    // Every waiter rechecks its own profiles, including on a shared flight.
    if (!current()) throw Error(unavailable)
    return { value, current }
  }

  private async run(owner: ReadOwner<T>, current: () => boolean) {
    if (this.active >= 4) await new Promise<void>((resolve) => this.waiting.push(resolve))
    else this.active++
    try {
      if (!current()) throw Error(unavailable)
      const result = await owner.read(current)
      if (!current()) throw Error(unavailable)
      return result
    } finally {
      const next = this.waiting.shift()
      if (next) next()
      else this.active--
    }
  }
}
