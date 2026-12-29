import { useCallback, useEffect, useRef, useState } from 'react'
import type { SessionOffer } from '../shared/gatewaySessions'
import type { Bot } from '../shared/types'
import { normalizedColor } from '../shared/identity'
import { Face, faceSize } from './Face'
import { LinkedFace } from './LinkedBots'

type Wanted = Pick<SessionOffer, 'gateway' | 'bot'>
const botKey = (item: Wanted) => JSON.stringify([item.gateway, item.bot.profile])

/** Photos for combined Sessions rows: one read per Bot, however many rows it
 * has, asked only once a row is on screen and only with a current offer. */
export function useSessionPhotos(rows: SessionOffer[] | undefined) {
  const [wanted, setWanted] = useState<ReadonlyMap<string, Wanted>>(new Map())
  const [photos, setPhotos] = useState<Record<string, string | undefined>>({})
  const want = useCallback((item: SessionOffer) => setWanted(prior =>
    prior.has(botKey(item)) ? prior : new Map(prior).set(botKey(item), item)), [])
  const report = useCallback((key: string, url?: string) => setPhotos(prior => ({...prior, [key]: url})), [])
  const tickets = new Map(rows?.map(row => [botKey(row), row.ticket]))
  return {
    want,
    photo: (item: SessionOffer) => photos[botKey(item)],
    reads: [...wanted].map(([key, item]) =>
      <Photo key={key} id={key} gateway={item.gateway} profile={item.bot.profile} ticket={tickets.get(key)} report={report}/>),
  }
}

// The Blob URL lives only as long as this list, and drops when the source or
// its picture changes. A refused read waits for the next offer.
function Photo({id, gateway, profile, ticket, report}: {
  id: string; gateway: string; profile: string; ticket?: string; report: (id: string, url?: string) => void
}) {
  const [view] = useState(() => crypto.randomUUID())
  const [revision, refresh] = useState(0)
  const [retry, again] = useState(0)
  const asked = useRef<number>(undefined)
  const offer = useRef(ticket)
  offer.current = ticket
  const shown = useRef<string>(undefined)
  const mounted = useRef(true)
  const show = (url?: string) => {
    if (shown.current) URL.revokeObjectURL(shown.current)
    shown.current = url
    report(id, url)
  }
  useEffect(() => {
    mounted.current = true
    const off = window.hq.listen(event => {
      if (event.kind === 'gatewayPortraitChanged' && (event.source === undefined || event.source === gateway)) {
        show()
        refresh(n => n + 1)
      }
    })
    return () => { mounted.current = false; off(); show() }
  }, [])
  useEffect(() => {
    if (!ticket || asked.current === revision) return
    asked.current = revision
    const current = () => mounted.current && asked.current === revision
    void window.hq.call('gatewayBrowse', {action: 'portrait', view, id: gateway, profile, ticket}).then(result => {
      if (current() && result.portrait?.length)
        show(URL.createObjectURL(new Blob([new Uint8Array(result.portrait)], {type: 'image/png'})))
    }).catch(() => {
      if (!current()) return
      asked.current = undefined
      if (offer.current !== ticket) again(n => n + 1)
    })
  }, [ticket, revision, retry])
  return null
}

export function SessionFace({item, local, photo, want}: {
  item: SessionOffer; local?: Bot; photo?: string; want: (item: SessionOffer) => void
}) {
  const ref = useRef<HTMLSpanElement>(null)
  const size = faceSize.inline
  useEffect(() => {
    const node = ref.current
    if (!node) return
    const observer = new IntersectionObserver(entries => {
      if (entries.some(entry => entry.isIntersecting)) want(item)
    })
    observer.observe(node)
    return () => observer.disconnect()
  }, [item.gateway, item.bot.profile, !!local])
  // This window's own Bot is drawn as everywhere else in the window.
  if (local) return <Face bot={local} size={size} still/>
  return <span ref={ref} style={{display: 'inline-flex', width: size, height: size, flexShrink: 0}}>
    {photo
      ? <Face bot={{...item.bot.face, shape: item.bot.face?.shape ?? 'blob',
          color: item.bot.face?.color ?? normalizedColor(null, item.bot.profile), image: photo}} size={size} still/>
      : <LinkedFace bot={item.bot} size={size}/>}
  </span>
}
