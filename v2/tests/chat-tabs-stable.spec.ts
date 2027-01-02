import {test,expect,jasper,type Fixture} from './support/fixture'
function seed(server:Fixture){
 for(const [id,title] of [['jasper-paper','Paper stock'],['jasper-ink','Ink samples'],['jasper-board','Linen board']]){
  server.threads.set(id,[{role:'assistant',text:'Fictional studio note',row_id:1}])
   server.pinnedSessions.add(id)
   server.titles.set(id,title)
 }
}
test('an open empty chat and its local draft stay visible without creating or removing sessions',async({hq:{app,page,server}})=>{
 seed(server)
 server.threads.set('jasper-empty',[]);server.titles.set('jasper-empty','Empty studio draft')
 await jasper(page)
 await app.evaluate(({BrowserWindow})=>BrowserWindow.getAllWindows()[0].webContents.send('hq:event',
  {kind:'navigate',action:'chat',profile:'jasper',sid:'jasper-empty'}))
 const bar=page.locator('.chat-tabs'),tab=bar.locator('[data-chat="jasper-empty"]')
 await expect(tab).toHaveAttribute('aria-current','true')
 await page.locator('#composer').fill('Keep this local draft')
 await bar.locator('.main-tab').click()
 await expect(tab).toBeVisible()
 await tab.click()
 await expect(page.locator('#composer')).toHaveValue('Keep this local draft')
 await page.locator('#composer').fill('')
 await bar.locator('.main-tab').click()
 await expect(tab).toHaveCount(0)
 expect(server.calls.filter(c=>['session.create','session.mutate','prompt.submit'].includes(c.method))).toHaveLength(0)
})
test('opening and abandoning New Chat never creates an empty server session',async({hq:{page,server}})=>{
 seed(server)
 await jasper(page)
 await page.locator('.chat-tabs-new').click()
 await expect(page.locator('.chat-name')).toHaveText('New chat')
 await page.locator('.main-tab').click()
 expect(server.calls.filter(c=>c.method==='session.create')).toHaveLength(0)
})

for(const failing of [false,true])test(`remounted lower row keeps all chats through ${failing?'failed':'delayed'} expired read`,async({hq:{page,server}})=>{
 seed(server)
 await page.clock.install()
 await jasper(page)
 const bar=page.locator('.chat-tabs'),ids=()=>bar.locator('.chat-track [data-chat]').evaluateAll(nodes=>nodes.map(n=>n.getAttribute('data-chat')))
 await expect(bar).toContainText('Paper stock')
 const before=await ids()
 const answer=server.answer.bind(server)
 let blocked=true,attempts=0
 let release!:()=>void
 const gate=new Promise<void>(resolve=>{release=resolve})
 server.answer=(profile,method,p)=>{
  if(method==='session.list'&&p.scope==='stored'){
   attempts++
   if(blocked)return failing?Promise.reject(Error('temporarily unavailable')):gate.then(()=>answer(profile,method,p))
  }
  return answer(profile,method,p)
 }
 await page.clock.fastForward(16001)
 await bar.locator('[data-chat="jasper-paper"]').click()
 await expect.poll(()=>attempts).toBeGreaterThan(0)
 expect(await ids()).toEqual(before)
 if(failing){
  blocked=false
  await page.clock.fastForward(5001)
  await expect.poll(()=>attempts).toBeGreaterThan(1)
 }else release()
 await expect(bar).toContainText('Linen board')
 for(const id of before){await bar.locator(`[data-chat="${id}"]`).click();expect(await ids()).toEqual(before)}
})
test('root titles, previews and stored titles survive sparse live rows without opening chats',async({hq:{page,server}})=>{
 seed(server)
 const answer=server.answer.bind(server)
 server.answer=(profile,method,p)=>{
  const result=answer(profile,method,p)
  if(method!=='session.list'||profile!=='jasper')return result
  const page=result as {sessions:Record<string,unknown>[]}
  if(p.scope==='live')return {...page,sessions:[{id:'jasper-paper',session_id:'jasper-paper',title:null,root_title:'',running:false}]}
  return {...page,sessions:page.sessions.map(row=>row.id==='jasper-ink'?{...row,title:null,root_title:'Ink root name'}:row.id==='jasper-board'?{...row,title:'',preview:'**Linen** preview'}:row)}
 }
 await jasper(page)
 const bar=page.locator('.chat-tabs')
 await expect.soft(bar).toContainText('Paper stock')
 await expect.soft(bar).toContainText('Ink root name')
 await expect.soft(bar).toContainText('Linen preview')
 expect(server.calls.filter(c=>c.method==='session.open'&&c.params.session_id!=='jasper-main')).toHaveLength(0)
})
test('title-only event renames an unopened chat in the lower row, Bots and Sessions without opening it',async({hq:{page,server}})=>{
 seed(server)
 await jasper(page)
 const bar=page.locator('.chat-tabs')
 await expect(bar).toContainText('Paper stock')
 server.titles.set('jasper-paper','Generated studio title')
 server.send('jasper','jasper-paper','session.title',{title:'Generated studio title'})
 await expect(bar).toContainText('Generated studio title')
 await expect(bar).not.toContainText('Paper stock')
 expect(server.calls.filter(c=>c.method==='session.open'&&c.params.session_id==='jasper-paper')).toHaveLength(0)
 await bar.locator('.chat-tabs-all').click()
 await expect(page.locator('.other-sessions')).toContainText('Generated studio title')
})
test('a title event updates a restored unopened upper-tab label without changing its order or opening it',async({hq:{page,server}})=>{
 seed(server)
 await jasper(page)
 await page.locator('.chat-tabs [data-chat="jasper-paper"]').click()
 await page.locator('.chat-tabs .main-tab').click()
 await page.reload()
 await expect(page.locator('.chat .chat-name')).toHaveText('Jasper')
 await expect(page.locator('.window-tabs').getByRole('tab',{name:'Paper stock',exact:true})).toBeVisible()
 const before=await page.locator('.window-tabs [role="tab"]').allTextContents()
 const opens=server.calls.filter(c=>c.method==='session.open'&&c.params.session_id==='jasper-paper').length
 server.titles.set('jasper-paper','Generated studio title')
 server.send('jasper','jasper-paper','session.title',{title:'Generated studio title'})
 await expect(page.locator('.window-tabs').getByRole('tab',{name:'Generated studio title',exact:true})).toBeVisible()
 const after=await page.locator('.window-tabs [role="tab"]').allTextContents()
 expect(after).toEqual(before.map(name=>name.replace('Paper stock','Generated studio title')))
 expect(server.calls.filter(c=>c.method==='session.open'&&c.params.session_id==='jasper-paper')).toHaveLength(opens)
})
test('known empty sessions do not count; unknown, pinned and working empties remain; first message reveals a chat',async({hq:{page,server}})=>{
 seed(server)
 for(const id of ['jasper-empty','jasper-pin','jasper-unknown','jasper-working']){server.threads.set(id,[]);server.titles.set(id,id)}
 server.pinnedSessions.add('jasper-pin');server.active.set('jasper-working','run')
 const answer=server.answer.bind(server)
 server.answer=(profile,method,p)=>{
  const result=answer(profile,method,p)
  if(method!=='session.list')return result
  const list=result as {sessions:Record<string,unknown>[]}
  return {...list,sessions:list.sessions.map(row=>row.id==='jasper-unknown'?{...row,message_count:undefined}:row)}
 }
 await jasper(page)
 const bar=page.locator('.chat-tabs')
 await expect(bar.locator('[data-chat="jasper-empty"]')).toHaveCount(0)
 for(const id of ['pin','working'])await expect(bar.locator(`[data-chat="jasper-${id}"]`)).toBeVisible()
 // Unknown counts stay discoverable in All, but do not auto-open a recent tab.
 await expect(bar.locator('[data-chat="jasper-unknown"]')).toHaveCount(0)
 await expect(bar.locator('.chat-tabs-all')).toContainText('All 6')
 server.threads.get('jasper-empty')!.push({role:'user',text:'First message',row_id:1})
 server.titles.set('jasper-empty','A real conversation')
 server.send('jasper','jasper-empty','session.title',{title:'A real conversation'})
 await expect(bar.locator('.chat-tabs-all')).toContainText('All 7')
 await bar.locator('.chat-tabs-all').click()
 await expect(page.locator('.other-sessions')).toContainText('jasper-unknown')
 await expect(page.locator('.other-sessions')).toContainText('A real conversation')
})
