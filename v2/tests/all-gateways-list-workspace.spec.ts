import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

test('All Gateways reuses sort/group choices, isolates preferences and creates duplicate-name chats on their selected owner',async({hq},info)=>{
  test.setTimeout(120000)
  const {app,page,server,resize}=hq
  const studio=new Fixture()
  studio.profiles=['jasper','tulip','atlas'].map(name=>studio.profiles.find(p=>p.name===name)!)
  studio.profiles.forEach((p,i)=>{
    p.ui_meta['hermes-bots']={...p.ui_meta['hermes-bots'],pinned:false,sectionName:i===1?'Garden':'Workshop'}
    p.canonical_session={id:p.name+'-main',last_active:100+i*100}
  })
  const ids=()=>app.evaluate(({BrowserWindow})=>BrowserWindow.getAllWindows().map(w=>w.id))
  try{
    server.profiles=server.profiles.filter(p=>['default','jasper','cove'].includes(p.name))
    await page.reload()
    await jasper(page)
    await resize(1230,840)
    await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'})
    await page.locator('#composer').fill('Keep the local draft.')
    const single=await page.evaluate(()=>JSON.parse(localStorage.getItem('hq.settings')||'{}'))
    await installStudio(app,studio)
    await app.evaluate(()=>{(globalThis as any).studioAttempts=1})
    await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio',stayInPicker:true}),base)
    await page.evaluate(() => window.hq.call('gatewayTabs', {enabled:true}))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio',{name:/^All Gateways/}).click()
    const before=await ids()
    const away=page.locator('#bot-list').getByRole('region',{name:'Studio',exact:true})
    await expect(away.locator('.bot-entry')).toHaveCount(3)
    const choose=async(parent:string,label:string)=>{
      await page.getByRole('button',{name:'Filter and sort Bots',exact:true}).click()
      await page.getByRole('menuitem',{name:parent,exact:true}).press('ArrowRight')
      await page.getByRole('menuitemradio',{name:label,exact:true}).click()
    }
    await choose('Group by','None')
    await choose('Sort by','Manual')
    // The All Gateways choices never reach the single-gateway view. Turning the
    // setting on writes that view's defaults out, so compare by meaning.
    const stored=()=>page.evaluate(()=>{const p=JSON.parse(localStorage.getItem('hq.settings')||'{}');return [p.botSort??'recent',!!p.flatBots,p.rowOrder]})
    const unchanged=[single.botSort??'recent',!!single.flatBots,single.rowOrder]
    expect(await stored()).toEqual(unchanged)
    const manual=await away.locator('.bot-button').allTextContents()
    await choose('Sort by','Recent activity')
    const recent=await away.locator('.bot-button').allTextContents()
    expect(recent).not.toEqual(manual)
    expect(recent[0]).toContain('Atlas')
    await choose('Group by','Sections')
    await expect(away.locator('.all-gateway-subheading')).toHaveText(['Workshop','Garden'])
    expect(await stored()).toEqual(unchanged)
    for(const colorScheme of ['light','dark'] as const){
      await page.emulateMedia({colorScheme,reducedMotion:'reduce'})
      await page.screenshot({path:info.outputPath('groups-'+colorScheme+'.png')})
    }
    await page.getByRole('button',{name:'Start chat in a tab',exact:true}).click()
    const picker=page.getByRole('dialog',{name:'New Chat With…',exact:true})
    await expect(picker).toBeVisible()
    await expect(picker.getByRole('button',{name:'Jasper · This Mac · @jasper',exact:true})).toBeVisible()
    await expect(picker.getByRole('button',{name:'Jasper · Studio · @jasper',exact:true})).toBeVisible()
    const creates=server.calls.filter(c=>c.method==='session.create').length
    const remoteCreates=studio.calls.filter(c=>c.method==='session.create').length
    await picker.getByRole('button',{name:'Jasper · Studio · @jasper',exact:true}).click()
    await page.screenshot({path:info.outputPath('picker-dark.png')})
    await resize(520,500)
    await page.screenshot({path:info.outputPath('picker-compact.png')})
    await resize(1230,840)
    expect(studio.calls.filter(c=>c.method==='session.create')).toHaveLength(remoteCreates)
    await picker.getByRole('button',{name:'New Chat',exact:true}).click()
    await expect(page.locator('.all-gateway-chat .chat-name')).toHaveText('New chat · Studio')
    await expect(page.locator('#linked-composer')).toBeEnabled()
    await page.locator('#linked-composer').fill('A new Studio conversation.')
    await page.getByRole('button',{name:'Send message',exact:true}).click()
    await expect.poll(()=>studio.calls.filter(c=>c.method==='prompt.submit'&&c.params.text==='A new Studio conversation.').length).toBe(1)
    expect(server.calls.filter(c=>c.method==='session.create')).toHaveLength(creates)
    const sent=studio.calls.find(c=>c.method==='prompt.submit'&&c.params.text==='A new Studio conversation.')!
    expect(sent.profile).toBe('jasper')
    expect(sent.params.session_id).not.toBe('jasper-main')
    expect(await ids()).toEqual(before)
    studio.complete('jasper','The new conversation is ready.',String(sent.params.session_id))
    await page.locator('.side-top').getByRole('button',{name:'New chat',exact:true}).click()
    await picker.getByRole('button',{name:'Jasper · This Mac · @jasper',exact:true}).click()
    await picker.getByRole('button',{name:'New Chat',exact:true}).click()
    await expect(page.locator('#composer')).toBeEnabled()
    await expect(page.locator('.chat-name:visible')).toContainText('This Mac')
    await page.locator('#composer').fill('A new local conversation.')
    await page.getByRole('button',{name:'Send message',exact:true}).click()
    await expect.poll(()=>server.calls.filter(c=>c.method==='prompt.submit'&&c.params.text==='A new local conversation.').length).toBe(1)
    expect(studio.calls.filter(c=>c.method==='prompt.submit'&&c.params.text==='A new local conversation.')).toHaveLength(0)
    const localSent=server.calls.find(c=>c.method==='prompt.submit'&&c.params.text==='A new local conversation.')!
    server.complete('jasper','Local reply.',String(localSent.params.session_id))
    await page.locator('#bot-list').getByRole('button',{name:'Jasper · This Mac',exact:true}).click()
    await expect(page.locator('#composer')).toHaveValue('Keep the local draft.')
    await page.getByRole('button',{name:'Start chat in a tab',exact:true}).click()
    await resize(520,500)
    await page.keyboard.press('Escape')
    await expect(picker).toHaveCount(0)
    await expect(page.locator('#composer')).toHaveValue('Keep the local draft.')
    await resize(1230,840)
    studio.offline=true
    for(const socket of studio.gateway.clients)socket.terminate()
    await expect(away.locator('.bot-entry')).toHaveCount(0)
    await page.getByRole('button',{name:'Start chat in a tab',exact:true}).click()
    await expect(picker.getByRole('button',{name:'Jasper · Studio · @jasper',exact:true})).toHaveCount(0)
    await expect(picker.locator('.all-gateway-picker').getByRole('status')).toContainText('Offline')
    await picker.getByRole('button',{name:'Cancel',exact:true}).click()
    await page.reload()
    await expect(page.locator('.side-top .page-heading button')).toContainText('All Gateways')
    await expect(page.locator('#bot-list .all-gateway-subheading').first()).toBeVisible()
    expect(await ids()).toEqual(before)
  }finally{
    for(const socket of studio.gateway.clients)socket.terminate()
    studio.gateway.close()
  }
})
