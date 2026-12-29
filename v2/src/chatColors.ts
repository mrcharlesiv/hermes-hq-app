import type { HeadColor } from './hq/heads/head'
import { INK, TONES } from './hq/heads/robot'

let colorCtx: CanvasRenderingContext2D | undefined
const rgbCache = new Map<string, number[]>()
function readRgb(color: string) {
  const key = color.trim()
  const cached = rgbCache.get(key)
  if (cached) return cached
  colorCtx ??= document.createElement('canvas').getContext('2d', { willReadFrequently: true })!
  colorCtx.fillStyle = key
  colorCtx.fillRect(0, 0, 1, 1)
  const channels = Array.from(colorCtx.getImageData(0, 0, 1, 1).data.slice(0, 3))
  if (rgbCache.size > 256) rgbCache.clear()
  rgbCache.set(key, channels)
  return channels
}
export function applyColors(value: string, dark: boolean, face?: HeadColor, root = document.documentElement) {
  const mode = dark ? 'dark' : 'light'
  if (root === document.documentElement && root.dataset.theme !== mode) root.dataset.theme = mode
  const rgb = readRgb
  const linear = (c: number) => (c / 255 <= 0.04045 ? c / 3294.6 : ((c / 255 + 0.055) / 1.055) ** 2.4)
  const luminance = (channels: number[]) => {
    const [r, g, b] = channels.map(linear)
    return r * 0.2126 + g * 0.7152 + b * 0.0722
  }
  const contrast = (a: number, b: number) => (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)
  const palette = getComputedStyle(root)
  const text = rgb(palette.getPropertyValue('--text'))
  const source = rgb(face === 'ink' ? INK : face ? TONES[face].accent : value)
  // Match native ThemeResolver.paintMessage. Keep readable face colors exact. Start
  // other accents at their existing theme shade and deepen the fill under white text.
  let shade = face ? source : source.map((c) => Math.round(c * (dark ? 0.875 : 0.94)))
  if (face === 'paper') {
    const pane = rgb(palette.getPropertyValue('--pane'))
    shade = pane.map((c, i) => Math.round(c + (text[i] - c) * (dark ? 0.22 : 0.17)))
  } else if (dark && luminance(source) < 0.0113) {
    // Keep ink visible against the dark chat pane.
    shade = rgb(palette.getPropertyValue('--ink-bubble'))
  } else if (!face || contrast(luminance(source), 1) < 4.5) {
    const start = shade
    for (let keep = 99; keep >= 0 && contrast(luminance(shade), 1) < 4.7; keep--) {
      shade = start.map((c) => Math.round((c * keep) / 100))
    }
  }
  // Icons and outlines need their own contrast against each surface.
  const backgrounds = ['--pane', '--rail', '--surface'].map((name) =>
    luminance(rgb(palette.getPropertyValue(name))),
  )
  let ink = shade
  for (let step = 1; step <= 10; step++) {
    const light = luminance(ink)
    if (backgrounds.every((bg) => contrast(light, bg) >= 4.5)) break
    ink = shade.map((c, i) => Math.round(c + ((text[i] - c) * step) / 10))
  }
  const setVar = (name: string, next: string) => {
    if (root.style.getPropertyValue(name) !== next) root.style.setProperty(name, next)
  }
  setVar('--accent', 'rgb(' + shade.join(',') + ')')
  setVar('--accent-ink', 'rgb(' + ink.join(',') + ')')
  setVar('--on-accent', face === 'paper' ? 'var(--text)' : 'var(--on-solid)')
  setVar('--bot-color', value)
}
