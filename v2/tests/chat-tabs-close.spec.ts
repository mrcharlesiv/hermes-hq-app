import {join} from 'node:path'
import {test,expect,jasper,Fixture} from './support/fixture'
import {base,installStudio} from './support/studio'
test.use({visualReferences:true,withWorkspace:true})
const names=['Paper stock','Ink samples','Linen board','Studio notes','Print proofs','Book binding','Cover ideas','Shipping plan','Review checklist']
function seed(server:Fixture){
 for(const [i,name] of names.entries()){
  const id='jasper-review-'+i
  server.threads.set(id,[{role:'assistant',text:'Fictional studio review note.',row_id:1}]);server.titles.set(id,name)
 }
 server.unreadSessions.add('jasper-review-0');server.active.set('jasper-review-1','run');server.pinnedSessions.add('jasper-review-2')
 server.threads.set('atlas-proof',[{role:'assistant',text:'A separate fictional proof.',row_id:1}]);server.titles.set('atlas-proof','Atlas proof');server.pinnedSessions.add('atlas-proof')
}
test('closable lower chips preserve drafts, survive restart, and reopen only on a visit or new activity',async({hq})=>{
 seed(hq.server)
 let session=hq,{page,resize}=session
 const server=hq.server
 const bar=()=>page.locator('.chat-tabs')
 const chip=(n:number)=>bar().locator(`[data-chat="jasper-review-${n}"]`)
 const closeFor=(n:number)=>bar().getByRole('button',{name:'Close tab for '+names[n],exact:true})
 const capture=async(name:string)=>{
  if(process.env.HQ_CHAT_TAB_EVIDENCE)await page.screenshot({path:join(process.env.HQ_CHAT_TAB_EVIDENCE,name+'.png'),scale:'css'})
 }
 await resize(1280,800);await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'});await jasper(page)
 const inspector=page.getByRole('button',{name:'Inspector',exact:true})
 if(await inspector.getAttribute('aria-expanded')==='true')await inspector.click()
 await expect(bar().locator('.chat-track [data-chat]')).toHaveCount(3)
 await expect(bar().locator('.chat-tabs-all')).toContainText('All 9')
 for(const n of [3,4,5,6,7,8])await expect(chip(n)).toHaveCount(0)
 await page.mouse.move(8,400);await capture('after-nine')
 await chip(1).hover();await expect(closeFor(1)).toHaveCSS('opacity','1')
 expect(await closeFor(1).boundingBox()).toMatchObject({width:20,height:20})
 expect(await closeFor(1).locator('svg').boundingBox()).toMatchObject({width:13,height:13})
 await capture('hover-close')
 await chip(1).focus();await page.keyboard.press('Tab');await expect(closeFor(1)).toBeFocused()
 await page.mouse.move(8,400);await page.emulateMedia({colorScheme:'dark',reducedMotion:'reduce'});await expect(page.locator('html')).toHaveAttribute('data-theme','dark');await capture('dark')
 await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'})
 await chip(2).press('Shift+F10');await page.getByRole('menuitem',{name:'Close tab',exact:true}).press('Enter')
 await expect(chip(2)).toHaveCount(0);expect(server.pinnedSessions.has('jasper-review-2')).toBe(true)
 await chip(0).getByRole('img',{name:'Unread'}).waitFor();await chip(1).getByRole('img',{name:'Working'}).waitFor()
 await page.mouse.move(8,400);await capture('unread-and-working')
 session=await session.relaunch();page=session.page;resize=session.resize;await resize(1280,800);await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'})
 await expect(bar()).toBeVisible();await expect(chip(2)).toHaveCount(0)
 await chip(0).click({button:'middle'});await expect(chip(0)).toHaveCount(0)
 expect(server.unreadSessions.has('jasper-review-0')).toBe(true)
 await chip(1).press('Delete');await expect(bar().locator('.chat-track [data-chat]')).toHaveCount(0)
 expect(server.active.has('jasper-review-1')).toBe(true)
 await expect(bar().getByRole('button',{name:/Close tab for Bot Chat/})).toHaveCount(0)
 await page.mouse.move(8,400);await capture('all-closed')
 session=await session.relaunch();page=session.page;resize=session.resize;await resize(1280,800);await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'})
 await expect(bar()).toBeVisible();await expect(bar().locator('.chat-track [data-chat]')).toHaveCount(0)
 server.unreadSessions.add('jasper-review-1');server.complete('jasper','A new fictional reply.','jasper-review-1')
 await expect(chip(1)).toBeVisible();await expect(chip(0)).toHaveCount(0)
 server.active.set('jasper-review-0','new-run');server.send('jasper','jasper-review-0','message.start',{})
 await expect(chip(0)).toBeVisible()
 await chip(0).click();await page.locator('#composer').fill('Keep this local draft')
 await closeFor(0).focus();await closeFor(0).press('Enter')
 await expect(chip(0)).toHaveCount(0)
 await expect(page.locator('.window-tabs').getByRole('tab',{name:'Paper stock',exact:true})).toBeVisible()
 await page.locator('.window-tabs').getByRole('tab',{name:'Paper stock',exact:true}).click()
 await expect(chip(0)).toBeVisible();await expect(page.locator('#composer')).toHaveValue('Keep this local draft')
 await resize(520,500)
 await chip(0).press('Home');await expect(bar().locator('.main-tab')).toBeFocused()
 await chip(0).press('End');await expect(bar().locator('.chat-track [data-chat]').last()).toBeFocused()
 await capture('narrow')
 await resize(1280,800)
 await page.locator('.sidebar').getByTitle('Atlas',{exact:true}).click()
 const atlas=bar().locator('[data-chat="atlas-proof"]');await expect(atlas).toBeVisible();await atlas.press('Delete');await expect(atlas).toHaveCount(0)
 await page.locator('.sidebar').getByTitle('Jasper',{exact:true}).click()
 await expect(chip(0)).toBeVisible();await expect(chip(2)).toHaveCount(0)
 await chip(0).focus()
 const shortcut=await session.app.evaluate(({Menu})=>{
  const item=Menu.getApplicationMenu()!.items.flatMap(top=>top.submenu?.items??[]).find(item=>item.label==='Close Chat')!
  item.click();return item.accelerator
 })
 expect(shortcut).toBe('CmdOrCtrl+W')
 await expect(page.locator('.window-tabs').getByRole('tab',{name:'Jasper',exact:true})).toHaveCount(0)
 await page.locator('.sidebar').getByTitle('Jasper',{exact:true}).click()
 await expect(chip(0)).toBeVisible()
 expect(server.calls.filter(call=>['prompt.submit','session.interrupt'].includes(call.method)||call.method==='session.mutate'&&['archive','delete'].includes(String(call.params.operation)))).toHaveLength(0)
})
test('opening all nine from All keeps protected chats and stable survivor positions within the seven-chip cap',async({hq:{page,server}})=>{
 seed(server);await jasper(page)
 const bar=page.locator('.chat-tabs'),track=bar.locator('.chat-track [data-chat]')
 let before=await track.evaluateAll(nodes=>nodes.map(node=>node.getAttribute('data-chat')))
 for(const [i,name] of names.entries()){
  await bar.locator('.chat-tabs-all').click()
  await page.locator('.other-sessions').getByRole('button',{name:new RegExp('^'+name)}).first().click()
  await expect(bar.locator(`[data-chat="jasper-review-${i}"]`)).toHaveAttribute('aria-current','true')
  const after=await track.evaluateAll(nodes=>nodes.map(node=>node.getAttribute('data-chat')))
  expect(after.length).toBeLessThanOrEqual(7)
  expect(after).toContain('jasper-review-1');expect(after).toContain('jasper-review-2')
  expect(after.filter(id=>before.includes(id))).toEqual(before.filter(id=>after.includes(id)))
  await expect(bar.locator('.chat-tabs-all')).toContainText('All 9')
  before=after
 }
})
test('first-run seeding keeps an older saved upper chat missing from the first directory page without opening it',async({hq:{app,page,server}})=>{
 seed(server)
 server.threads.set('jasper-older',[{role:'assistant',text:'Fictional older note.',row_id:1}]);server.titles.set('jasper-older','Older studio chat')
 await jasper(page)
 await app.evaluate(({BrowserWindow})=>BrowserWindow.getAllWindows()[0].webContents.send('hq:event',{kind:'navigate',action:'chat',profile:'jasper',sid:'jasper-older'}))
 await expect(page.locator('.chat-tabs [data-chat="jasper-older"]')).toHaveAttribute('aria-current','true')
 await page.locator('.chat-tabs .main-tab').click()
 const answer=server.answer.bind(server)
 server.answer=(profile,method,p)=>{
  const result=answer(profile,method,p)
  if(method!=='session.list')return result
  const list=result as {sessions:{id:string}[]}
  return {...list,sessions:list.sessions.filter(row=>row.id!=='jasper-older')}
 }
 const opens=server.calls.filter(c=>c.method==='session.open'&&c.params.session_id==='jasper-older').length
 await page.evaluate(()=>localStorage.removeItem('hq.chat-tabs.v1'));await page.reload()
 await expect(page.locator('.chat-tabs [data-chat="jasper-older"]')).toContainText('Older studio chat')
 expect(server.calls.filter(c=>c.method==='session.open'&&c.params.session_id==='jasper-older')).toHaveLength(opens)
})
test('closing an identical session ID stays in its own gateway and survives reload',async({hq:{app,page,server}})=>{
 const studio=new Fixture(),id='jasper-shared'
 for(const [fixture,title] of [[server,'Local sample'],[studio,'Remote sample']] as const){
  fixture.threads.set(id,[{role:'assistant',text:'A fictional gateway-specific note.',row_id:1}]);fixture.titles.set(id,title);fixture.pinnedSessions.add(id)
 }
 try{
  await installStudio(app,studio)
  await app.evaluate(()=>{(globalThis as typeof globalThis&{studioAttempts:number}).studioAttempts=1})
  await jasper(page)
  await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio'}),base)
  await expect.poll(()=>app.windows().length).toBe(2)
  const remote=app.windows().find(window=>window!==page)!
  await jasper(remote)
  const localChip=page.locator('.chat-tabs [data-chat="jasper-shared"]'),remoteChip=remote.locator('.chat-tabs [data-chat="jasper-shared"]')
  await expect(localChip).toBeVisible();await expect(remoteChip).toBeVisible()
  await localChip.press('Delete');await expect(localChip).toHaveCount(0);await expect(remoteChip).toBeVisible()
  await page.reload();await expect(page.locator('.chat-tabs')).toBeVisible();await expect(localChip).toHaveCount(0)
  await remoteChip.click();await remote.locator('#composer').fill('Remote draft stays remote')
  await remoteChip.press('Delete');await expect(remoteChip).toHaveCount(0)
  await remote.locator('.window-tabs').getByRole('tab',{name:'Remote sample',exact:true}).click()
  await expect(remoteChip).toBeVisible();await expect(remote.locator('#composer')).toHaveValue('Remote draft stays remote')
  await expect(localChip).toHaveCount(0)
 }finally{for(const socket of studio.gateway.clients)socket.terminate();studio.gateway.close()}
})
