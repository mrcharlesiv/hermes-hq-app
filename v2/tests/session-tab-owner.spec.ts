import {test,expect,jasper,Fixture} from './support/fixture'
import {base,installStudio} from './support/studio'
test.use({visualReferences:true})
test('All Gateways upper tabs keep empty-local and remote gateway names separate for the same session ID',async({hq:{app,page,server}})=>{
 const studio=new Fixture(),id='jasper-same'
 for(const [fixture,title] of [[server,'Local paper'],[studio,'Remote linen']] as const){fixture.threads.set(id,[{role:'assistant',text:'Fictional scoped sample.',row_id:1}]);fixture.titles.set(id,title)}
 try{
  await installStudio(app,studio);await app.evaluate(()=>{(globalThis as typeof globalThis&{studioAttempts:number}).studioAttempts=1})
  await jasper(page);await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio'}),base)
  await expect.poll(()=>app.windows().length).toBe(2)
  const remote=app.windows().find(w=>w!==page)!
  await jasper(remote)
  // Only an All Gateways window holds tabs of both gateways.
  await page.evaluate(()=>window.hq.call('gatewayTabs',{enabled:true}))
  const bar=(window:typeof page)=>window.locator('.window-tabs')
  const tab=(window:typeof page,name:string)=>bar(window).getByRole('tab',{name,exact:true})
  await app.evaluate(({BrowserWindow},sid)=>{for(const win of BrowserWindow.getAllWindows())win.webContents.send('hq:event',{kind:'navigate',action:'chat',profile:'jasper',sid})},id)
  await expect(page.locator('.chat .chat-name')).toHaveText('Local paper');await expect(remote.locator('.chat .chat-name')).toHaveText('Remote linen')
  await expect(tab(page,'Local paper')).toBeVisible();await expect(tab(remote,'Remote linen')).toBeVisible()
  await page.locator('.side-top .page-heading button').click()
  await page.getByRole('menuitemradio',{name:/^All Gateways/}).click()
  await page.locator('#bot-list').getByRole('region',{name:'Studio',exact:true}).getByRole('button',{name:'Jasper · Studio',exact:true}).click()
  await expect(page.locator('#linked-composer')).toBeEnabled()
  await page.locator('.all-gateway-chat').getByRole('button',{name:'Chats',exact:true}).click()
  await page.locator('.linked-sessions').getByRole('button',{name:/Remote linen/}).click()
  await expect(tab(page,'Local paper')).toBeVisible();await expect(tab(page,'Remote linen')).toBeVisible()
  await expect(tab(remote,'Local paper')).toHaveCount(0)
  const opens=[server,studio].map(f=>f.calls.filter(c=>c.method==='session.open').length)
  // Each window has its own socket to the fictional gateway.
  studio.titles.set(id,'Remote generated')
  const seq=studio.seq.get(id)??0
  for(const socket of studio.gateway.clients){studio.seq.set(id,seq);studio.sockets.set('jasper',socket);studio.send('jasper',id,'session.title',{title:'Remote generated'})}
  for(const window of [page,remote])await expect(tab(window,'Remote generated')).toBeVisible()
  await expect(tab(page,'Local paper')).toBeVisible()
  server.titles.set(id,'Local generated')
  // This fixture edits the list directly, without a change event. Ask for
  // a fresh page even within the ordinary list's short reuse window.
  await page.evaluate(()=>window.hq.call('sessions',{profile:'jasper',scope:'stored',refresh:true}))
  await expect(tab(page,'Local generated')).toBeVisible();await expect(tab(page,'Remote generated')).toBeVisible()
  await expect(tab(remote,'Local generated')).toHaveCount(0)
  expect([server,studio].map(f=>f.calls.filter(c=>c.method==='session.open').length)).toEqual(opens)
 }finally{for(const socket of studio.gateway.clients)socket.terminate();studio.gateway.close()}
})
