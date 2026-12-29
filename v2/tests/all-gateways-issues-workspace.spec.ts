import {expect, Fixture, jasper, test} from './support/fixture'
import {base, installStudio} from './support/studio'
import {mkdir} from 'node:fs/promises'
import {join} from 'node:path'
import type {Page} from '@playwright/test'

const sid='jasper-desk'
const prepare=(fixture:Fixture,owner:string)=>{
  fixture.profiles=fixture.profiles.slice(0,10)
  fixture.profiles.forEach((p,i)=>{
    p.ui_meta['hermes-bots']={...p.ui_meta['hermes-bots'],pinned:false}
    p.canonical_session={id:p.name+'-main',last_active:100+i*100}
  })
  fixture.threads.set(sid,[{row_id:1,role:'assistant',text:owner+' desk reply.',content:owner+' desk reply.',timestamp:200}])
  fixture.titles.set(sid,owner+' desk notes')
  fixture.pinnedSessions.add(sid)
}
const choose=async(page:Page,parent:string,value:string)=>{
  await page.getByRole('button',{name:'Filter and sort Bots',exact:true}).click()
  await page.getByRole('menuitem',{name:parent,exact:true}).press('ArrowRight')
  await page.getByRole('menuitemradio',{name:value,exact:true}).click()
}
const snapshot=(fixture:Fixture)=>JSON.stringify({profiles:fixture.profiles,pins:[...fixture.pinnedSessions],unread:[...fixture.unreadSessions],threads:[...fixture.threads],titles:[...fixture.titles]})
const writes=(fixture:Fixture)=>fixture.calls.filter(c=>['profiles.configure','session.mutate','prompt.submit','session.create'].includes(c.method))
const shot=async(page:Page,name:string)=>{
  if(!process.env.HQ_LIST_ISSUES_SHOTS)return
  await mkdir(process.env.HQ_LIST_ISSUES_SHOTS,{recursive:true})
  await page.mouse.move(900,400)
  await page.screenshot({path:join(process.env.HQ_LIST_ISSUES_SHOTS,name+'.png')})
}

test('gateway blocks retain Manual order and Sections place Unassigned last with independent recent sorting',async({hq})=>{
  test.setTimeout(120000)
  const {app,page,server,resize}=hq,studio=new Fixture()
  prepare(server,'Local');prepare(studio,'Studio')
  try{
    await jasper(page)
    await page.evaluate(()=>{
      const p=JSON.parse(localStorage.getItem('hq.settings')||'{}')
      localStorage.setItem('hq.settings',JSON.stringify({...p,sections:['Unassigned','Home','Work'],pinnedLook:'rows'}))
    })
    await page.reload();await jasper(page)
    await installStudio(app,studio)
    await app.evaluate(()=>{(globalThis as any).studioAttempts=1})
    await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio',stayInPicker:true}),base)
    await page.evaluate(()=>window.hq.call('gatewayTabs',{enabled:true}))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio',{name:'All Gateways',exact:true}).click()
    await resize(1240,880)
    const group=(name:string)=>page.locator('#bot-list').getByRole('region',{name,exact:true})
    await expect(group('Studio').locator('.bot-entry')).toHaveCount(10)
    await choose(page,'Group by','None');await choose(page,'Sort by','Manual')
    const own=snapshot(server),remote=snapshot(studio)
    expect(await group('Studio').locator('.bot-button').evaluateAll(all=>all.map(b=>b.getAttribute('aria-label')))).toEqual(studio.profiles.map(p=>p.ui_meta['hermes-bots'].title+' · Studio'))
    await choose(page,'Sort by','Recent activity')
    expect(await group('Studio').locator('.bot-button').evaluateAll(all=>all.map(b=>b.getAttribute('aria-label')))).toEqual([...studio.profiles].reverse().map(p=>p.ui_meta['hermes-bots'].title+' · Studio'))
    await choose(page,'Group by','Sections')
    for(const scheme of ['light','dark'] as const){
      await page.emulateMedia({colorScheme:scheme,reducedMotion:'reduce'})
      await group('This Mac').locator('.group-title').first().scrollIntoViewIfNeeded()
      await shot(page,'sections-'+scheme)
      await group('Studio').locator('.group-title').first().scrollIntoViewIfNeeded()
      await shot(page,'sections-studio-'+scheme)
    }
    await resize(520,600)
    await page.getByRole('navigation',{name:'Workspace'}).getByRole('button',{name:'Chat',exact:true}).click()
    await shot(page,'sections-compact-dark')
    await resize(1240,880)
    const headers=(name:string)=>group(name).locator('.all-gateway-subheading button[aria-expanded]').allTextContents()
    expect(await headers('This Mac')).toEqual(['Home','Work','Unassigned'])
    expect(await headers('Studio')).toEqual(['Work','Home','Unassigned'])
    const work=group('Studio').locator('.all-gateway-subgroup').filter({has:page.getByRole('button',{name:'Work',exact:true})}).locator('.bot-button')
    expect(await work.allTextContents()).toEqual(expect.arrayContaining([expect.stringContaining('Jasper')]))
    expect(await work.evaluateAll(all=>all.map(b=>b.getAttribute('aria-label')))).toEqual(['Orbit · Studio','Tulip · Studio','Atlas · Studio','Jasper · Studio'])
    await choose(page,'Sort by','Manual')
    expect(await work.evaluateAll(all=>all.map(b=>b.getAttribute('aria-label')))).toEqual(['Jasper · Studio','Atlas · Studio','Tulip · Studio','Orbit · Studio'])
    // Metadata and session state are presentation inputs, never rewritten by sorting.
    expect(snapshot(server)).toBe(own);expect(snapshot(studio)).toBe(remote)
    // The fallback stays last: its menu and the last user's menu must not
    // offer moves that cannot change the visible order.
    const heading=(name:string)=>group('This Mac').locator('.all-gateway-subheading').filter({has:page.getByRole('button',{name,exact:true})})
    await heading('Unassigned').click({button:'right'})
    await expect(page.getByRole('menuitem',{name:'Move up',exact:true})).toBeDisabled()
    await expect(page.getByRole('menuitem',{name:'Move down',exact:true})).toBeDisabled()
    await page.keyboard.press('Escape')
    await heading('Work').click({button:'right'})
    await expect(page.getByRole('menuitem',{name:'Move up',exact:true})).toBeEnabled()
    await expect(page.getByRole('menuitem',{name:'Move down',exact:true})).toBeDisabled()
    await page.keyboard.press('Escape')
  }finally{for(const socket of studio.gateway.clients)socket.terminate();studio.gateway.close()}
})

test('duplicate Bot and child IDs stay owner-qualified through open pin read focus offline and sign-out without per-Bot reads',async({hq},info)=>{
  test.setTimeout(180000)
  const {app,page,server,resize}=hq,studio=new Fixture()
  prepare(server,'Local');prepare(studio,'Studio')
  try{
    await jasper(page)
    await page.evaluate(()=>{
      const p=JSON.parse(localStorage.getItem('hq.settings')||'{}')
      localStorage.setItem('hq.settings',JSON.stringify({...p,pinnedLook:'rows'}))
    })
    await page.reload();await jasper(page)
    await page.locator('#composer').fill('Keep the local draft.')
    await installStudio(app,studio)
    await app.evaluate(()=>{(globalThis as any).studioAttempts=1})
    await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio',stayInPicker:true}),base)
    const account=await page.evaluate(async()=> (await window.hq.call('gatewayTabs',{})).gateways.find(g=>g.name==='Studio'))
    if(!account)throw Error('Missing fixture gateway')
    await app.evaluate((_electron,{origin,sid})=>{
      const g=globalThis as any,previous=globalThis.fetch
      g.issueSidebarReads=[]
      globalThis.fetch=async(input:any,init?:any)=>{
        const url=new URL(input instanceof Request?input.url:input)
        if(url.origin===origin&&url.pathname==='/api/profiles/sessions/sidebar'){
          g.issueSidebarReads.push(url.origin)
          return Response.json({recents:{sessions:[{profile:'jasper',id:sid,title:'Studio desk notes',pinned:true,unread:true}]}})
        }
        return previous(input,init)
      }
    },{origin:base,sid})
    await page.evaluate(()=>window.hq.call('gatewayTabs',{enabled:true}))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio',{name:'All Gateways',exact:true}).click()
    await resize(1240,880)
    const list=page.locator('#bot-list')
    const under=(name:string)=>list.getByRole('group',{name:'Chats under Jasper'+(name?' · '+name:''),exact:true})
    await expect(under('Studio')).toContainText('Studio desk notes')
    await expect(under('')).toContainText('Local desk notes')
    const local=snapshot(server),localWrites=writes(server).length
    const untouched=()=>{expect(snapshot(server)).toBe(local);expect(writes(server)).toHaveLength(localWrites)}
    const reads=()=>app.evaluate(()=>(globalThis as any).issueSidebarReads.length as number)
    await page.waitForTimeout(1000)
    const initial=await reads(),localInitial=server.calls.filter(c=>c.method==='session.list').length
    await page.evaluate(()=>window.dispatchEvent(new Event('focus')))
    await expect.poll(reads).toBeGreaterThan(initial)
    await page.waitForTimeout(1000)
    const focusReads=(await reads())-initial,localFocusReads=server.calls.filter(c=>c.method==='session.list').length-localInitial
    expect(focusReads).toBeLessThanOrEqual(2)
    const settled=await reads()
    // Redraws caused by in-window sort choices do not read each Bot again.
    await choose(page,'Sort by','Manual');untouched()
    await choose(page,'Sort by','Recent activity');untouched()
    await page.waitForTimeout(1000)
    expect(await reads()).toBe(settled)
    await info.attach('focus-request-counts',{body:JSON.stringify({botsPerGateway:10,remoteLoadReads:initial,remoteFocusReads:focusReads,localFocusSessionLists:localFocusReads,sortRedrawReads:(await reads())-settled}),contentType:'application/json'})
    console.log('ISSUE_FOCUS_COUNTS '+JSON.stringify({botsPerGateway:10,remoteLoadReads:initial,remoteFocusReads:focusReads,localFocusSessionLists:localFocusReads,sortRedrawReads:(await reads())-settled}))
    untouched()
    await under('Studio').getByRole('button',{name:/Studio desk notes/}).click()
    await expect(page.locator('.all-gateway-chat .chat-name')).toHaveText('Studio desk notes · Studio')
    await expect(page.locator('.all-gateway-chat .message')).toContainText('Studio desk reply.')
    await expect.poll(()=>studio.calls.filter(c=>c.method==='session.resume'&&c.params.session_id===sid).length).toBeGreaterThan(0)
    expect(server.calls.filter(c=>c.method==='session.resume'&&c.params.session_id===sid)).toHaveLength(0)
    untouched()
    const remoteRow=()=>list.getByRole('button',{name:'Jasper · Studio',exact:true})
    await remoteRow().click({button:'right'})
    await page.getByRole('menuitem',{name:'Pin Bot',exact:true}).click()
    await expect.poll(()=>studio.profiles.find(p=>p.name==='jasper')!.ui_meta['hermes-bots'].pinned).toBe(true)
    untouched()
    await remoteRow().click({button:'right'})
    await page.getByRole('menuitem',{name:'Mark as unread',exact:true}).click()
    await expect(remoteRow().locator('..')).toHaveClass(/unread/)
    untouched()
    await remoteRow().click({button:'right'})
    await page.getByRole('menuitem',{name:'Mark as read',exact:true}).click()
    await expect(remoteRow().locator('..')).not.toHaveClass(/unread/)
    untouched()
    await list.getByRole('button',{name:'Jasper · This Mac',exact:true}).click()
    await expect(page.locator('#composer')).toHaveValue('Keep the local draft.')
    await expect(under('Studio')).toContainText('Studio desk notes')
    untouched()
    await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'})
    await shot(page,'children-owner-isolation-light')
    studio.offline=true
    for(const socket of studio.gateway.clients)socket.terminate()
    await expect(list.getByRole('region',{name:'Studio',exact:true}).locator('.bot-entry')).toHaveCount(0)
    await expect(under('')).toContainText('Local desk notes');untouched()
    await expect.poll(()=>app.windows().length).toBe(2)
    const owner=app.windows().find(window=>window!==page)!
    await owner.evaluate(()=>window.hq.call('gatewaySignOut',undefined)).catch(error=>{
      // Signing out destroys the invoking renderer before its IPC can reply.
      if(!owner.isClosed())throw error
    })
    await expect.poll(()=>owner.isClosed()).toBe(true)
    expect((await page.evaluate(()=>window.hq.call('gatewayTabs',{}))).gateways.some(g=>g.id===account.id)).toBe(false)
    await expect(list.getByRole('region',{name:'Studio',exact:true})).toHaveCount(0)
    await expect(under('')).toContainText('Local desk notes');untouched()
    expect(app.windows()).toHaveLength(1)
    // Once only one gateway remains, the selector becomes its static name.
    await expect(page.locator('.side-top .page-heading')).toContainText('This Mac')
  }finally{for(const socket of studio.gateway.clients)socket.terminate();studio.gateway.close()}
})
