import type { Page } from '@playwright/test'

export type DrawnRow = { key: string; node?: number; faceNode?: number; decoded?: boolean; x: number; y: number; width: number; height: number; picture: string; text: string }
export type DrawnFrame = { at: number; hidden: boolean; boundary?: boolean; rows: DrawnRow[]; chat: string; loading: string }
export type FrameMetric = { frames: number; ms: number }
export type SmoothSummary = {
  sampled: number; drawn: number; missing: FrameMetric; defaults: FrameMetric; moved: FrameMetric; loading: FrameMetric
  flashes: { key: string; kind: string; from: number; to: number; frames: number }[]
}

// Integrate sample intervals, not a guessed 60Hz. Missing rAFs are not invented.
export function summarizeFrames(frames: DrawnFrame[], baseline: DrawnRow[]): SmoothSummary {
  const metric = (): FrameMetric => ({ frames: 0, ms: 0 })
  const out: SmoothSummary = { sampled: frames.length, drawn: 0, missing: metric(), defaults: metric(), moved: metric(), loading: metric(), flashes: [] }
  const open = new Map<string, { key: string; kind: string; from: number; frames: number }>()
  for (const [i, frame] of frames.entries()) {
    if (frame.hidden || frame.boundary) continue
    out.drawn++
    const dt = Math.max(0, (frames[i + 1]?.at ?? frame.at) - frame.at)
    let missing = false, defaults = false, moved = false
    for (const row of baseline) {
      const next = frame.rows.find(r => r.key === row.key)
      const anomalies = {
        missing: !next,
        defaults: !!next && row.picture !== 'default face' && next.picture === 'default face',
        moved: !!next && (Math.abs(next.x - row.x) > 1 || Math.abs(next.y - row.y) > 1),
      }
      missing ||= anomalies.missing; defaults ||= anomalies.defaults; moved ||= anomalies.moved
      for (const [kind, bad] of Object.entries(anomalies)) {
        const key = row.key + ':' + kind, previous = open.get(key)
        if (bad) {
          if (previous) previous.frames++
          else open.set(key, { key: row.key, kind, from: frame.at, frames: 1 })
        } else if (previous) {
          // A flash is a bad painted state followed by recovery, not deletion.
          out.flashes.push({ ...previous, to: frame.at }); open.delete(key)
        }
      }
    }
    for (const [name, bad] of Object.entries({ missing, defaults, moved, loading: !!frame.loading })) {
      if (bad) { const m = out[name as 'missing' | 'defaults' | 'moved' | 'loading']; m.frames++; m.ms += dt }
    }
  }
  return out
}

export async function beginFrames(page: Page) {
  await page.evaluate(() => {
    const g = globalThis as any
    if (g.smoothCapture) g.smoothCapture.running = false
    const capture = g.smoothCapture = { running: true, frames: [] as any[] }
    let nextNode = 0
    const nodes = new WeakMap<Element, number>()
    const nodeId = (node: Element | null) => {
      if (!node) return 0
      if (!nodes.has(node)) nodes.set(node, ++nextNode)
      return nodes.get(node)!
    }
    const visible = (el: Element) => {
      const box = el.getBoundingClientRect(), style = getComputedStyle(el)
      return box.width > 0 && box.height > 0 && style.visibility !== 'hidden' && style.display !== 'none'
    }
    const sample = (at: number, boundary = false) => {
      if (!capture.running) return
      const rows = [...document.querySelectorAll('#bot-list .bot-button')].filter(visible).map(node => {
        const box = node.getBoundingClientRect(), image = node.querySelector('img.face') as HTMLImageElement | null
        return { key: node.getAttribute('aria-label') || node.getAttribute('data-profile') || node.textContent,
          node: nodeId(node), faceNode: nodeId(node.querySelector('.source-face') || node.querySelector('.face')),
          x: box.x, y: box.y, width: box.width, height: box.height,
          picture: image ? image.currentSrc || image.src : 'default face', decoded: !!image?.complete && image.naturalWidth > 0, text: node.textContent || '' }
      })
      // Chromium can give an unpainted bubble inside closed <details> a
      // nonzero box. Check the actual paint state as well on each frame.
      const text = (selector: string) => [...document.querySelectorAll(selector)]
        .filter(n => visible(n) && n.checkVisibility()).map(n => n.textContent || '').join('\n')
      const statuses = text('.all-gateway-status,.empty-state,[role="status"]')
      capture.frames.push({ at, boundary, hidden: document.hidden || document.documentElement.hasAttribute('data-window-hidden'), rows,
        chat: text('.message'), loading: statuses.split('\n').filter(t => /Connecting|Loading|Opening|Reconnecting|Offline/.test(t)).join('\n') +
          ([...document.querySelectorAll('.spin[aria-label="Loading"]')].some(visible) ? '\n[loading spinner]' : '') })
    }
    const frame = (at: number) => { if (!capture.running) return; sample(at); requestAnimationFrame(frame) }
    // Visibility boundaries are not painted frames. They keep hidden wall time
    // out of interval integration if Chromium suspends rAF while hidden.
    const boundary = () => sample(performance.now(), true)
    document.addEventListener('visibilitychange', boundary)
    document.addEventListener('hq-window-visibility', boundary)
    g.smoothCapture.detach = () => {
      document.removeEventListener('visibilitychange', boundary)
      document.removeEventListener('hq-window-visibility', boundary)
    }
    requestAnimationFrame(frame)
  })
}
export async function readFrames(page: Page, stop = true): Promise<DrawnFrame[]> {
  return page.evaluate(stop => {
    const c = (globalThis as any).smoothCapture
    if (!c) return []
    if (stop) { c.running = false; c.detach?.() }
    return c.frames
  }, stop)
}
