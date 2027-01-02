import { imageSize } from './claw/browserImages'

export type Portrait = { version: string; read(): Promise<unknown> }
export type PortraitScope = { stamp: string; portrait: Portrait }
const unavailable = () => Error('This gateway picture is unavailable.')
export const portraitLimits = { input: 2_000_000, pixels: 4_000_000, side: 4096, output: 100_000, entries: 96, bytes: 4_000_000, active: 2, queued: 24 } as const

// Inspect raster signatures and dimensions before invoking a native decoder.
// A MIME label is not evidence; SVG (including a mislabeled SVG) never reaches it.
export function portraitBytes(value: unknown): Buffer {
  if (typeof value !== 'string' || value.length > Math.ceil(portraitLimits.input / 3) * 4 + 64) throw unavailable()
  const match = /^data:image\/(png|jpeg);base64,([A-Za-z0-9+/]+={0,2})$/.exec(value)
  if (!match) throw unavailable()
  const bytes = Buffer.from(match[2], 'base64')
  if (!bytes.length || bytes.length > portraitLimits.input || bytes.toString('base64') !== match[2]) throw unavailable()
  const png = bytes.subarray(0, 8).toString('hex') === '89504e470d0a1a0a'
  if ((match[1] === 'png') !== png) throw unavailable()
  const size = imageSize(bytes)
  if (!size || size.width > portraitLimits.side || size.height > portraitLimits.side || size.width * size.height > portraitLimits.pixels) throw unavailable()
  return bytes
}

/** Memory only. Authorization is rechecked even for cache hits and after every
 * await. The caller owns membership; the source owns profile and incarnation. */
export class GatewayPortraits {
  private cache = new Map<string, { bytes: Uint8Array; source: string }>()
  private flights = new Map<string, Promise<Uint8Array | undefined>>()
  private active = 0
  private pending: (() => void)[] = []
  private size = 0
  private epochs = new Map<string, number>()
  constructor(private source: (id: string, profile: string) => PortraitScope | undefined,
    private normalize: (bytes: Buffer) => Uint8Array,
    private revoked: (id?: string) => void = () => {}) {}

  revoke(id?: string, notify = true) {
    if (id === undefined) {
      for (const entry of this.cache.values()) this.epochs.set(entry.source, (this.epochs.get(entry.source) ?? 0) + 1)
      // Also fence pending reads, including sources without a settled cache.
      for (const source of this.epochs.keys()) this.epochs.set(source, this.epochs.get(source)! + 1)
    } else this.epochs.set(id, (this.epochs.get(id) ?? 0) + 1)
    for (const [key, entry] of this.cache) if (id === undefined || entry.source === id) {
      this.size -= entry.bytes.byteLength
      this.cache.delete(key)
    }
    if (notify) this.revoked(id)
  }

  async read(id: string, profile: string, authorized: () => boolean): Promise<Uint8Array | undefined> {
    const scope = this.source(id, profile)
    if (!scope || !authorized()) throw unavailable()
    if (!this.epochs.has(id)) this.epochs.set(id, 0)
    const epoch = this.epochs.get(id)
    const key = JSON.stringify([id, profile, scope.stamp, scope.portrait.version, epoch])
    const current = () => {
      const next = this.source(id, profile)
      return authorized() && next?.stamp === scope.stamp && next.portrait.version === scope.portrait.version && this.epochs.get(id) === epoch
    }
    const hit = this.cache.get(key)
    if (hit && current()) {
      this.cache.delete(key); this.cache.set(key, hit)
      return hit.bytes.slice()
    }
    let flight = this.flights.get(key)
    if (!flight) {
      if (this.active >= portraitLimits.active && this.pending.length >= portraitLimits.queued) return
      flight = this.run(async () => {
        if (!current()) throw unavailable()
        const value = await scope.portrait.read()
        if (!current()) throw unavailable()
        if (value === undefined) return
        const bytes = this.normalize(portraitBytes(value))
        if (!current() || !bytes.byteLength || bytes.byteLength > portraitLimits.output) throw unavailable()
        while (this.cache.size >= portraitLimits.entries || this.size + bytes.byteLength > portraitLimits.bytes) {
          const oldest = this.cache.keys().next().value!
          this.size -= this.cache.get(oldest)!.bytes.byteLength
          this.cache.delete(oldest)
        }
        this.cache.set(key, {bytes, source: id}); this.size += bytes.byteLength
        return bytes
      }).catch(() => {
        // RPC/decoder diagnostics may contain a source path or endpoint. Never
        // forward them across the window boundary, even on a failed read.
        throw unavailable()
      }).finally(() => { if (this.flights.get(key) === flight) this.flights.delete(key) })
      this.flights.set(key, flight)
    }
    const bytes = await flight
    if (!current()) throw unavailable()
    return bytes?.slice()
  }
  private async run<T>(task: () => Promise<T>) {
    if (this.active >= portraitLimits.active) await new Promise<void>(resolve => this.pending.push(resolve))
    else this.active++
    try { return await task() }
    finally { const next = this.pending.shift(); if (next) next(); else this.active-- }
  }
}
