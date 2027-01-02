import { useEffect, useRef, useState, type ReactNode } from 'react'
import { useHQ } from '../store'
import { Face } from './Face'
import type { LinkedBot } from '../shared/linkedBots'
import { normalizedColor } from '../shared/identity'

/** A reusable, viewport-lazy portrait. No URLs or references cross IPC; the
 * Blob URL belongs only to this mounted presentation and is always revoked. */
export function SourceFace({source, bot, size, fallback, working, picker}: {source:string; bot:Pick<LinkedBot,'profile'|'face'>; size:number; fallback:ReactNode; working?:boolean
  /** Listed by the open Add Bots picker, which is not yet a saved link. */
  picker?:boolean}) {
  const sections = useHQ(s=>s.allGatewaySections)
  const current = useHQ(s=>s.allGatewayView)
  const view = picker ? undefined : current
  const row = sections?.find(s=>s.id===source && s.state==='online')?.bots.find(b=>b.profile===bot.profile)?.row
  const ref = useRef<HTMLSpanElement>(null)
  const [visible, show] = useState(false)
  const [leaseToken] = useState(()=>crypto.randomUUID())
  useEffect(()=>()=>{
    if (!view) void window.hq.call('gatewayBrowse',{action:'portraitStop',view:leaseToken}).catch(()=>{})
  },[source,bot.profile,view,leaseToken,visible])
  const [image, picture] = useState<{key:string; url:string}>()
  const [revision, refresh] = useState(0)
  const key = JSON.stringify([source,bot.profile,view,row,revision])
  useEffect(()=>{
    const node=ref.current
    if (!node) return
    const observer=new IntersectionObserver(entries=>show(entries.some(e=>e.isIntersecting)))
    observer.observe(node)
    return ()=>observer.disconnect()
  },[])
  useEffect(()=>window.hq.listen(event=>{
    if (event.kind==='gatewayPortraitChanged' && (event.source===undefined || event.source===source) || event.kind==='linkedBotsChanged') {
      picture(undefined); refresh(n=>n+1)
    }
  }),[source])
  useEffect(()=>{
    picture(undefined)
    if (!visible) return
    let live=true, url:string | undefined
    void window.hq.call('gatewayBrowse',{action:'portrait',view:view || leaseToken,id:source,profile:bot.profile,
      ...(view ? {row:row || 'unavailable'} : {}), ...(picker ? {picker:true} : {})}).then(result=>{
        if (!live || !result.portrait?.length) return
        url=URL.createObjectURL(new Blob([new Uint8Array(result.portrait)],{type:'image/png'}))
        picture({key,url})
      }).catch(()=>{/* Drawing is the offline/unsupported/error state. */})
    return ()=>{live=false;if(url)URL.revokeObjectURL(url)}
  },[visible,key,source,bot.profile,view,row])
  return <span ref={ref} className="source-face" style={{display:'inline-flex',width:size,height:size,flexShrink:0}}>
    {image?.key===key ? <Face bot={{...bot.face,shape:bot.face?.shape || 'blob',color:bot.face?.color || normalizedColor(null,bot.profile),image:image.url}} size={size} working={working}/> : fallback}
  </span>
}
