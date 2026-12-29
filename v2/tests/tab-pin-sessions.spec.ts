import {join} from 'node:path'
import {test,expect,jasper,type Fixture} from './support/fixture'
test.use({visualReferences:true,visualScale:2})
const evidence=process.env.HQ_TAB_PIN_EVIDENCE
const stamp=Date.now()/1000-7200
function add(server:Fixture,id:string,title:string){
 server.threads.set(id,[{role:'assistant',text:'A fictional studio note.',row_id:1}]);server.titles.set(id,title)
}
function seed(server:Fixture){
 add(server,'jasper-paper','Paper stock');add(server,'jasper-ink','Ink samples');add(server,'jasper-board','Linen board')
 for(const id of ['jasper-paper','jasper-ink','jasper-board'])server.unreadSessions.add(id)
}
// Delay list and change replies the way a distant gateway does.
function slow(server:Fixture,ms:()=>number){
 const answer=server.answer.bind(server)
 server.answer=(profile,method,params)=>{
  const wait=['session.list','session.mutate'].includes(method)?ms():0
  return wait?new Promise((done,fail)=>setTimeout(()=>{try{done(answer(profile,method,params))}catch(e){fail(e)}},wait)):answer(profile,method,params)
 }
}
test('Pin chat shows its pin at once on open and inactive tabs and survives refresh and restart',async({hq})=>{
 let {page,resize}=hq
 const {server}=hq
 seed(server);await resize(1280,800);await jasper(page)
 const chip=(id:string)=>page.locator(`.chat-tabs [data-chat="${id}"]`)
 await chip('jasper-paper').click();await expect(chip('jasper-paper')).toHaveAttribute('aria-current','true')
 await expect(chip('jasper-ink')).toBeVisible()
 let wait=3000
 slow(server,()=>wait)
 for(const id of ['jasper-ink','jasper-paper']){
  await chip(id).click({button:'right'})
  await page.getByRole('menuitem',{name:'Pin chat',exact:true}).click()
  await expect(chip(id).locator('.tab-pin')).toBeVisible({timeout:1000})
  await chip(id).press('Shift+F10')
  await expect(page.getByRole('menuitem',{name:'Unpin chat',exact:true})).toBeVisible()
  await page.keyboard.press('Escape')
  await expect.poll(()=>server.pinnedSessions.has(id),{timeout:20000}).toBe(true)
 }
 wait=0
 server.send('jasper','jasper-main','sessions.changed',{})
 await expect(chip('jasper-ink').locator('.tab-pin')).toBeVisible()
 await page.locator('.chat-tabs-all').click()
 const list=page.locator('.other-sessions')
 // An unread chat is listed under Active first, and still says it is pinned.
 await expect(list.getByRole('button',{name:/^Ink samples.*Pinned/})).toBeVisible()
 const next=await hq.relaunch();page=next.page;await next.resize(1280,800)
 await expect(chip('jasper-ink').locator('.tab-pin')).toBeVisible({timeout:16000})
})
test('a refused pin rolls back and says why',async({hq:{page,server}})=>{
 seed(server);await jasper(page)
 const ink=page.locator('.chat-tabs [data-chat="jasper-ink"]')
 await expect(ink).toBeVisible()
 const answer=server.answer.bind(server)
 server.answer=(profile,method,params)=>{
  if(method!=='session.mutate')return answer(profile,method,params)
  return new Promise((_,fail)=>setTimeout(()=>fail(Error('A fictional refusal')),1500))
 }
 await ink.click({button:'right'})
 await page.getByRole('menuitem',{name:'Pin chat',exact:true}).click()
 await expect(ink.locator('.tab-pin')).toBeVisible({timeout:1000})
 await expect(page.locator('.toast')).toContainText('Fixture request failed',{timeout:10000})
 await expect(ink.locator('.tab-pin')).toHaveCount(0)
})
for(const sparse of [false,true])test('a chat older than the first directory page keeps its tab and pin after restart'+(sparse?', from rows without a pinned field':''),async({hq})=>{
 let {page}=hq
 const {server}=hq
 add(server,'jasper-older','Older studio chat')
 for(let i=0;i<55;i++)add(server,'jasper-fill-'+i,'Filler '+i)
 const answer=server.answer.bind(server)
 server.answer=(profile,method,params)=>{
  const result=answer(profile,method,params)
  if(method!=='session.list')return result
  const list=result as {sessions:{id:string;started_at:number;pinned?:boolean}[];next_cursor?:string|null;scope:string}
  // The older chat sorts after every filler, as on a real gateway.
  if(list.scope!=='stored'||params.title)return list
  const all=(answer(profile,method,{...params,limit:1000,cursor:undefined}) as typeof list).sessions
   .map(row=>({...row,started_at:row.id==='jasper-older'?stamp-1000:stamp}))
   .sort((a,b)=>b.started_at-a.started_at)
  const rows=sparse?all.map(({pinned:_,...row})=>row):all
  const start=Number(params.cursor||0),end=start+Number(params.limit||50)
  return {...list,sessions:rows.slice(start,end),next_cursor:end<rows.length?String(end):null}
 }
 await jasper(page)
 const older=()=>page.locator('.chat-tabs [data-chat="jasper-older"]')
 await page.evaluate(()=>window.dispatchEvent(new Event('focus')))
 await hq.app.evaluate(({BrowserWindow})=>BrowserWindow.getAllWindows()[0].webContents.send('hq:event',{kind:'navigate',action:'chat',profile:'jasper',sid:'jasper-older'}))
 await expect(older()).toHaveAttribute('aria-current','true')
 await page.locator('.chat-tabs .main-tab').click()
 await older().click({button:'right'})
 await page.getByRole('menuitem',{name:'Pin chat',exact:true}).click()
 await expect(older().locator('.tab-pin')).toBeVisible({timeout:1000})
 await expect.poll(()=>server.pinnedSessions.has('jasper-older')).toBe(true)
 // No upper tab or loaded transcript may stand in for the list after restart.
 await page.evaluate(()=>{for(const key of Object.keys(localStorage))if(/window-tabs|windowTabs/i.test(key))localStorage.removeItem(key)})
 const next=await hq.relaunch();page=next.page
 await page.locator('.bot-button[data-profile="jasper"]').click()
 await expect(older()).toBeVisible({timeout:16000})
 await expect(older().locator('.tab-pin')).toBeVisible()
 await page.locator('.chat-tabs-all').click()
 await expect(page.locator('.other-sessions section').filter({has:page.locator('.section-title',{hasText:'Pinned'})})).toContainText('Older studio chat')
})
test('All N opens the full list at once on a slow gateway, without new requests or a lone task chat',async({hq:{page,server,resize}})=>{
 const names=['Paper stock','Ink samples','Linen board','Studio notes','Print proofs']
 names.forEach((name,i)=>{add(server,'jasper-list-'+i,name);server.pinnedSessions.add('jasper-list-'+i)})
 await resize(1280,800);await jasper(page)
 await expect(page.locator('.chat-tabs-all')).toContainText('All 5')
 const inspector=page.getByRole('button',{name:'Inspector',exact:true})
 if(await inspector.getAttribute('aria-expanded')==='true')await inspector.click()
 slow(server,()=>2000)
 const reads=()=>server.calls.filter(c=>c.method==='session.list').length
 await page.waitForTimeout(2500)
 const before=reads()
 await page.evaluate(()=>{
  const log=(window as any).listLog={counts:[] as number[],full:0,start:0}
  document.querySelector('.chat-tabs-all')!.addEventListener('click',()=>{log.start=performance.now()},{capture:true})
  const tick=()=>{
   const list=document.querySelector('.other-sessions')
   if(list&&log.start){
    const n=list.querySelectorAll('.session-pair').length
    if(log.counts.at(-1)!==n)log.counts.push(n)
    if(n===5&&!log.full)log.full=performance.now()-log.start
   }
   requestAnimationFrame(tick)
  };tick()
 })
 await page.locator('.chat-tabs-all').click()
 await expect(page.locator('.other-sessions .session-pair')).toHaveCount(5)
 if(evidence){await page.screenshot({path:join(evidence,'sessions-at-open-slow-gateway.png'),scale:'device'})}
 await page.waitForTimeout(5000)
 const log=await page.evaluate(()=>(window as any).listLog)
 console.log('SESSIONS_TIMING',JSON.stringify({full_ms:Math.round(log.full),counts:log.counts,reads:reads()-before}))
 expect(log.counts).toEqual([5])
 expect(log.full).toBeLessThan(1000)
 expect(reads()-before).toBeLessThanOrEqual(2)
})
test('tabs that appeared on their own stay after read and finished until closed',async({hq:{page,server}})=>{
 seed(server);server.unreadSessions.delete('jasper-board');server.active.set('jasper-board','run')
 await jasper(page)
 const track=page.locator('.chat-tabs .chat-track [data-chat]')
 await expect(track).toHaveCount(3)
 const before=await track.evaluateAll(nodes=>nodes.map(n=>n.getAttribute('data-chat')))
 server.unreadSessions.clear();server.active.clear()
 const changed=async()=>{
  const n=server.calls.filter(c=>c.method==='session.list').length
  server.send('jasper','jasper-main','sessions.changed',{})
  await expect.poll(()=>server.calls.filter(c=>c.method==='session.list').length).toBeGreaterThan(n)
 }
 await changed()
 await expect(page.locator('.chat-tabs .chat-track').getByRole('img')).toHaveCount(0)
 expect(await track.evaluateAll(nodes=>nodes.map(n=>n.getAttribute('data-chat')))).toEqual(before)
 await page.reload()
 await expect(track).toHaveCount(3)
 server.unreadSessions.add('jasper-ink');await changed()
 const ink=page.locator('.chat-tabs [data-chat="jasper-ink"]')
 await expect(ink.getByRole('img',{name:'Unread'})).toBeVisible()
 await ink.press('Delete');await expect(ink).toHaveCount(0)
 await changed();await page.waitForTimeout(1500);await expect(ink).toHaveCount(0)
})
test('the pin stays visible in light, dark and a narrow window, and a working chat can be pinned',async({hq:{page,server,resize}})=>{
 seed(server);server.pinnedSessions.add('jasper-paper');server.active.set('jasper-ink','run')
 await resize(1280,800);await jasper(page)
 const chip=(id:string)=>page.locator(`.chat-tabs [data-chat="${id}"]`)
 await chip('jasper-ink').press('Shift+F10')
 await page.getByRole('menuitem',{name:'Pin chat',exact:true}).click()
 await expect(chip('jasper-ink').locator('.tab-pin')).toBeVisible()
 await expect.poll(()=>server.pinnedSessions.has('jasper-ink')).toBe(true)
 for(const scheme of ['light','dark'] as const){
  await page.emulateMedia({colorScheme:scheme,reducedMotion:'reduce'})
  await expect(page.locator('html')).toHaveAttribute('data-theme',scheme)
  for(const id of ['jasper-paper','jasper-ink'])await expect(chip(id).locator('.tab-pin')).toBeInViewport({ratio:1})
  await page.mouse.move(8,400)
  if(evidence)await page.screenshot({path:join(evidence,'lower-row-pinned-'+scheme+'.png'),scale:'device'})
  await chip('jasper-paper').click({button:'right'})
  await expect(page.getByRole('menuitem',{name:'Unpin chat',exact:true})).toBeVisible()
  if(evidence)await page.screenshot({path:join(evidence,'menu-unpin-'+scheme+'.png'),scale:'device'})
  await page.keyboard.press('Escape')
 }
 await resize(520,500)
 await chip('jasper-paper').scrollIntoViewIfNeeded()
 await expect(chip('jasper-paper').locator('.tab-pin')).toBeInViewport({ratio:1})
 if(evidence)await page.screenshot({path:join(evidence,'lower-row-pinned-narrow.png'),scale:'device'})
})
