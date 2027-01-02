import { useEffect, useLayoutEffect, useRef, type MouseEvent, type PointerEvent } from 'react'

// A hold temporarily unfolds one bot. Normal clicks, wheel swipes, and drag to
// reorder keep their existing paths until the hold has actually been recognized.
export function useBotGlide(scope: string, expanded: boolean, show: (open: boolean) => void, cancelSwipe: () => void) {
  const cancel = useRef<(() => void) | undefined>(undefined)
  const consumeClick = useRef(false)
  const reveal = useRef<HTMLButtonElement | null>(null)
  useEffect(() => () => cancel.current?.(), [scope])

  // Reveal the children of the face just pressed without jumping past the bot.
  // A saved placement, search result or incoming reply must never scroll the list.
  useLayoutEffect(() => {
    const face = reveal.current
    reveal.current = null
    if (!expanded || !face) return
    const panel = document.getElementById(face.getAttribute('aria-controls') ?? '')
    const scroller = face.closest<HTMLElement>('.side-scroll')
    const bot = face.closest('.bot-entry')
    if (!panel || !scroller || !bot) return
    const observer = new ResizeObserver(() => {
      const bounds = scroller.getBoundingClientRect()
      const amount = Math.min(bot.getBoundingClientRect().top - bounds.top,
        panel.getBoundingClientRect().bottom - bounds.bottom)
      if (amount > 0) scroller.scrollTop += amount
      if (!panel.querySelector('[role="status"]')) observer.disconnect()
    })
    observer.observe(panel)
    return () => observer.disconnect()
  }, [scope, expanded])

  function onClick(e: MouseEvent<HTMLButtonElement>) {
    if (!expanded) reveal.current = e.currentTarget
    show(!expanded)
  }

  function onPointerDown(e: PointerEvent<HTMLButtonElement>) {
    cancel.current?.()
    consumeClick.current = false
    if (!e.isPrimary || e.button !== 0 || e.ctrlKey || e.metaKey || e.shiftKey ||
        window.matchMedia('(prefers-reduced-motion: reduce)').matches) return
    const button = e.currentTarget
    const { clientX, clientY, pointerId } = e
    const zone = button.getAttribute('aria-controls')
    if (!zone) return
    const id = zone
    let active = false
    let hit: HTMLButtonElement | null = null
    const timer = window.setTimeout(() => {
      if (!button.isConnected || button.disabled) return stop()
      try { button.setPointerCapture(pointerId) } catch { return stop() }
      active = true
      cancelSwipe()
      consumeClick.current = true
      button.dataset.holding = 'true'
      if (!expanded) {
        reveal.current = button
        show(true)
      }
    }, 300)

    function target(ev: globalThis.PointerEvent) {
      const container = document.getElementById(id)
      if (!container || !button.isConnected) return null
      const box = container.getBoundingClientRect()
      if (ev.clientX < box.left || ev.clientX > box.right || ev.clientY < box.top || ev.clientY > box.bottom) return null
      // Permit a straight downward slide in the indentation beside the titles.
      for (const row of container.querySelectorAll<HTMLButtonElement>('button[data-chat-key]')) {
        const rect = row.getBoundingClientRect()
        if (!row.disabled && ev.clientY >= rect.top && ev.clientY <= rect.bottom) return row
      }
      return null
    }

    function move(ev: globalThis.PointerEvent) {
      if (ev.pointerId !== pointerId) return
      if (!active) {
        if (Math.hypot(ev.clientX - clientX, ev.clientY - clientY) > 8) stop()
        return
      }
      const next = target(ev)
      if (next === hit) return
      if (hit) delete hit.dataset.gliding
      hit = next
      if (hit) hit.dataset.gliding = 'true'
    }

    function stop() {
      clearTimeout(timer)
      cancel.current = undefined
      window.removeEventListener('pointermove', move, true)
      window.removeEventListener('pointercancel', stop, true)
      window.removeEventListener('pointerup', finish, true)
      window.removeEventListener('blur', stop)
      window.removeEventListener('keydown', key, true)
      window.removeEventListener('dragstart', drag, true)
      button.removeEventListener('lostpointercapture', stop)
      delete button.dataset.holding
      if (hit) delete hit.dataset.gliding
      if (button.hasPointerCapture(pointerId)) button.releasePointerCapture(pointerId)
      if (active && !expanded) show(false)
    }
    function key(ev: KeyboardEvent) {
      if (ev.key === 'Escape') stop()
    }
    function drag(ev: DragEvent) {
      if (active) ev.preventDefault()
      else stop()
    }
    function finish(ev: globalThis.PointerEvent) {
      if (ev.pointerId !== pointerId) return
      const chosen = active && hit && target(ev) === hit ? hit : null
      chosen?.click()
      stop()
    }

    cancel.current = stop
    window.addEventListener('pointermove', move, true)
    window.addEventListener('pointerup', finish, true)
    window.addEventListener('pointercancel', stop, true)
    window.addEventListener('blur', stop)
    window.addEventListener('keydown', key, true)
    window.addEventListener('dragstart', drag, true)
    button.addEventListener('lostpointercapture', stop)
  }

  function onClickCapture(e: MouseEvent) {
    if (e.detail && consumeClick.current) {
      consumeClick.current = false
      e.preventDefault()
      e.stopPropagation()
    }
  }

  return { onPointerDown, onClickCapture, onClick }
}
