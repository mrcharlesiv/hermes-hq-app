import type {Page} from '@playwright/test'
import type {Fixture} from './fixture'
export const reviewNames=['Paper stock','Ink samples','Linen board','Studio notes','Print proofs','Book binding','Cover ideas','Shipping plan','Review checklist']
export function seedReview(server:Fixture){
 for(const [i,name] of reviewNames.entries()){
  const id='jasper-review-'+i
  server.threads.set(id,[{role:'assistant',text:'Fictional studio review note.',row_id:1}]);server.titles.set(id,name)
 }
 server.unreadSessions.add('jasper-review-0');server.active.set('jasper-review-1','run');server.pinnedSessions.add('jasper-review-2')
 server.threads.set('atlas-proof',[{role:'assistant',text:'A separate fictional proof.',row_id:1}]);server.titles.set('atlas-proof','Atlas proof');server.pinnedSessions.add('atlas-proof')
}
export async function upperChrome(page:Page){
 return page.locator('.window-bar').evaluate(root=>{
  const rect=(el:Element)=>{const r=el.getBoundingClientRect();return {x:r.x,y:r.y,width:r.width,height:r.height}}
  const properties=['height','paddingTop','paddingRight','paddingBottom','paddingLeft','fontSize','fontWeight','color','backgroundColor','borderTopWidth','borderRightWidth','borderBottomWidth','borderLeftWidth','borderTopLeftRadius','borderTopRightRadius','borderBottomLeftRadius','borderBottomRightRadius','boxShadow','transform','opacity']
  const css=(el:Element,pseudo?:string)=>{const style=getComputedStyle(el,pseudo);return Object.fromEntries(properties.map(key=>[key,(style as unknown as Record<string,string>)[key]]))}
  return {rect:rect(root),tabs:[...root.querySelectorAll('[role="tab"]')].map(el=>({text:el.textContent,rect:rect(el),css:css(el),before:css(el,'::before'),after:css(el,'::after')}))}
 })
}
export async function lowerGeometry(page:Page){
 return page.locator('.chat-tabs [data-chat]').evaluateAll(nodes=>nodes.map(el=>{
  const r=el.getBoundingClientRect(),label=el.querySelector('.ellipsis')!,lr=label.getBoundingClientRect(),s=getComputedStyle(label)
  return {id:el.getAttribute('data-chat'),x:r.x,y:r.y,width:r.width,height:r.height,labelX:lr.x,labelWidth:lr.width,labelHeight:lr.height,scrollWidth:label.scrollWidth,clientWidth:label.clientWidth,text:label.textContent,overflow:s.textOverflow,font:s.fontSize,weight:s.fontWeight}
 }))
}
