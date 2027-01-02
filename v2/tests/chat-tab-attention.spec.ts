import {join} from 'node:path'
import {test,expect,jasper} from './support/fixture'
test.use({visualReferences:true,visualScale:2})
test('seven attention chips expose overflow and a read elsewhere keeps both automatic and explicit tabs',async({hq})=>{
 const {page,server}=hq
 for(let i=0;i<9;i++){const id='jasper-attention-'+i;server.threads.set(id,[{role:'assistant',text:'Fictional unread sample.',row_id:1}]);server.titles.set(id,'Attention sample '+i);server.unreadSessions.add(id)}
 await hq.resize(1280,800);await jasper(page)
 const track=page.locator('.chat-tabs .chat-track [data-chat]'),all=page.locator('.chat-tabs-all')
 await expect(track).toHaveCount(7);await expect(all).toContainText('All 9');await expect(all.getByRole('img',{name:'Unread',exact:true})).toBeVisible()
 if(process.env.HQ_CHAT_TAB_EVIDENCE){await page.mouse.move(8,400);await page.screenshot({path:join(process.env.HQ_CHAT_TAB_EVIDENCE,'overflow-unread.png'),scale:'device'})}
 const refresh=async()=>{
  const before=server.calls.filter(c=>c.method==='session.list').length
  server.send('jasper','jasper-main','sessions.changed',{})
  await expect.poll(()=>server.calls.filter(c=>c.method==='session.list').length).toBeGreaterThan(before)
 }
 const shown=await track.evaluateAll(nodes=>nodes.map(node=>node.getAttribute('data-chat')))
 server.unreadSessions.clear();await refresh()
 await expect(track.getByRole('img')).toHaveCount(0);await expect(all.getByRole('img',{name:'Unread',exact:true})).toHaveCount(0)
 expect(await track.evaluateAll(nodes=>nodes.map(node=>node.getAttribute('data-chat')))).toEqual(shown)
 const automatic=track.first();await automatic.press('Delete');await expect(track).toHaveCount(6)
 await refresh();await expect(track).toHaveCount(6)
 await all.click();await page.locator('.other-sessions').getByRole('button',{name:/^Attention sample 0/}).first().click()
 const explicit=page.locator('.chat-tabs [data-chat="jasper-attention-0"]')
 await expect(explicit).toHaveAttribute('aria-current','true');await page.locator('.chat-tabs .main-tab').click()
 server.unreadSessions.add('jasper-attention-0');await refresh();await expect(explicit).toBeVisible()
 server.unreadSessions.clear();await refresh();await expect(explicit).toBeVisible();await expect(explicit.getByRole('img',{name:'Unread',exact:true})).toHaveCount(0)
})
