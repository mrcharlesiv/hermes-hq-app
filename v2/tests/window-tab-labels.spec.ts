import {test,expect,jasper,Fixture} from './support/fixture'
import {base,installStudio} from './support/studio'
test.use({visualReferences:true})
for(const restart of [false,true])test(`several new background upper tabs learn delayed titles without a click${restart?' after restart':''}`,async({hq})=>{
 let session=hq,page=hq.page
 const server=hq.server
 server.threads.set('jasper-seed',[{role:'assistant',text:'Fictional seed.',row_id:1}]);server.titles.set('jasper-seed','Seed notes')
 await session.resize(1280,800);await jasper(page)
 const ids:string[]=[]
 for(let i=0;i<3;i++){
  await page.locator('.chat-tabs-new').click();await page.locator('#composer').fill('Fictional first message '+i);await page.locator('#composer').press('Enter')
  await expect(page.locator('.assistant .bubble').last()).toContainText('Received')
  const create=server.calls.filter(c=>c.method==='session.create'&&c.params.title!=='Bot Chat').at(-1)!
  ids.push('jasper-'+create.params.request_id)
  await page.locator('.window-tabs').getByRole('tab',{name:'Jasper',exact:true}).click()
 }
 if(restart){session=await session.relaunch();page=session.page;await expect(page.locator('.chat .chat-name')).toHaveText('Jasper')}
 const tabs=page.locator('.window-tabs [role="tab"]'),before=await tabs.allTextContents()
 const opens=server.calls.filter(c=>c.method==='session.open').length
 for(const [i,id] of ids.entries()){
  server.titles.set(id,'Generated sample '+i);server.send('jasper',id,'session.title',{title:'Generated sample '+i})
 }
 for(let i=0;i<3;i++)await expect(page.locator('.window-tabs').getByRole('tab',{name:'Generated sample '+i,exact:true})).toBeVisible()
 expect(await tabs.count()).toBe(before.length)
 expect(server.calls.filter(c=>c.method==='session.open')).toHaveLength(opens)
 await page.reload()
 for(let i=0;i<3;i++)await expect(page.locator('.window-tabs').getByRole('tab',{name:'Generated sample '+i,exact:true})).toBeVisible()
})
test('an existing list read repairs restored upper placeholders from root titles and previews without opens',async({hq})=>{
 let session=hq,page=hq.page
 const server=hq.server,ids=['jasper-root','jasper-preview']
 for(const id of ids){server.threads.set(id,[{role:'assistant',text:'Fictional sample.',row_id:1}]);server.titles.set(id,'New chat')}
 await jasper(page)
 for(const sid of ids){
  await hq.app.evaluate(({BrowserWindow},sid)=>BrowserWindow.getAllWindows()[0].webContents.send('hq:event',{kind:'navigate',action:'chat',profile:'jasper',sid}),sid)
  await expect(page.locator('.chat .chat-name')).toHaveText('New chat')
  await page.locator('.window-tabs').getByRole('tab',{name:'Jasper',exact:true}).click()
 }
 const answer=server.answer.bind(server)
 server.answer=(profile,method,p)=>{
  const result=answer(profile,method,p)
  if(method!=='session.list')return result
  const list=result as {sessions:Record<string,unknown>[]}
  return {...list,sessions:list.sessions.map(row=>row.id===ids[0]?{...row,title:'New chat',root_title:'Paper root name'}:row.id===ids[1]?{...row,title:'Untitled chat',preview:'**Linen** review'}:row)}
 }
 const opens=server.calls.filter(c=>c.method==='session.open'&&ids.includes(String(c.params.session_id))).length
 session=await session.relaunch();page=session.page
 for(const name of ['Paper root name','Linen review'])await expect(page.locator('.window-tabs').getByRole('tab',{name,exact:true})).toBeVisible()
 expect(server.calls.filter(c=>c.method==='session.open'&&ids.includes(String(c.params.session_id)))).toHaveLength(opens)
})
test('background upper title events with duplicate session IDs stay on their owning gateway',async({hq:{app,page,server}})=>{
 const studio=new Fixture(),id='jasper-shared'
 for(const fixture of [server,studio]){fixture.threads.set(id,[{role:'assistant',text:'Fictional gateway note.',row_id:1}]);fixture.titles.set(id,'New chat')}
 try{
  await installStudio(app,studio);await app.evaluate(()=>{(globalThis as typeof globalThis&{studioAttempts:number}).studioAttempts=1})
  await jasper(page);await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio'}),base)
  await expect.poll(()=>app.windows().length).toBe(2)
  const remote=app.windows().find(w=>w!==page)!
  await jasper(remote)
  await app.evaluate(({BrowserWindow},sid)=>{for(const win of BrowserWindow.getAllWindows())win.webContents.send('hq:event',{kind:'navigate',action:'chat',profile:'jasper',sid})},id)
  for(const window of [page,remote]){await expect(window.locator('.chat .chat-name')).toHaveText('New chat');await window.locator('.window-tabs').getByRole('tab',{name:'Jasper',exact:true}).click()}
  server.titles.set(id,'Local paper');server.send('jasper',id,'session.title',{title:'Local paper'})
  await expect(page.locator('.window-tabs').getByRole('tab',{name:'Local paper',exact:true})).toBeVisible()
  await expect(remote.locator('.window-tabs').getByRole('tab',{name:'Local paper',exact:true})).toHaveCount(0)
  studio.titles.set(id,'Remote linen');studio.send('jasper',id,'session.title',{title:'Remote linen'})
  await expect(remote.locator('.window-tabs').getByRole('tab',{name:'Remote linen',exact:true})).toBeVisible()
  await expect(page.locator('.window-tabs').getByRole('tab',{name:'Remote linen',exact:true})).toHaveCount(0)
 }finally{for(const socket of studio.gateway.clients)socket.terminate();studio.gateway.close()}
})
