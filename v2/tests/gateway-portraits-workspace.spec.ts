import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'
import type { Page } from '@playwright/test'

async function fictionalPhoto(page: Page, color: string) {
  return page.evaluate(color=>{
    const canvas=document.createElement('canvas');canvas.width=canvas.height=96
    const pen=canvas.getContext('2d')!;pen.fillStyle=color;pen.fillRect(0,0,96,96)
    pen.fillStyle='#ffffff';pen.fillRect(24,24,48,48)
    return canvas.toDataURL()
  },color)
}
function photo(fixture:Fixture, image:string) {
  const row=fixture.profiles.find(p=>p.name==='jasper')!
  row.has_avatar=true;row.ui_meta['hermes-bots'].imageKind='photo'
  row.ui_meta_revisions ??= {};row.ui_meta_revisions['hermes-bots']=(row.ui_meta_revisions['hermes-bots'] || 0)+1
  fixture.avatars.set('jasper',image)
}
async function pixels(page: Page, selector: string) {
  return page.locator(selector).evaluate(async node=>{
    const image=node as HTMLImageElement
    if(!image.complete)await new Promise<void>((resolve,reject)=>{image.onload=()=>resolve();image.onerror=reject})
    const canvas=document.createElement('canvas');canvas.width=canvas.height=1
    canvas.getContext('2d')!.drawImage(image,0,0,1,1,0,0,1,1)
    return [...canvas.getContext('2d')!.getImageData(0,0,1,1).data]
  })
}

test('remote portraits stay with their offered owner in list, header and explicit saved links', async ({hq},info)=>{
  test.setTimeout(180000)
  const {app,page,server,resize}=hq
  const quiet=await app.evaluate(({BrowserWindow})=>({loaded:process.env.Q_ELECTRON_QUIET_LOADED,
    windows:BrowserWindow.getAllWindows().map(w=>({opacity:w.getOpacity(),focusable:w.isFocusable(),focused:w.isFocused()}))}))
  await info.attach('quiet-state',{body:JSON.stringify(quiet),contentType:'application/json'})
  if(quiet.loaded) for(const state of quiet.windows) {
    expect(state.opacity).toBe(0);expect(state.focusable).toBe(false);expect(state.focused).toBe(false)
  }
  const studio=new Fixture()
  studio.profiles=studio.profiles.filter(p=>p.name==='jasper')
  const answer=studio.answer.bind(studio)
  let releasePicture!:()=>void, gated=true
  const pictureReady=new Promise<void>(resolve=>{releasePicture=resolve})
  studio.answer=(profile,method,params)=>{
    if(gated && method==='profiles.get_asset' && params.name==='jasper') {
      gated=false
      return pictureReady.then(()=>answer(profile,method,params))
    }
    return answer(profile,method,params)
  }
  server.profiles=server.profiles.filter(p=>['default','jasper'].includes(p.name))
  try {
    const local=await fictionalPhoto(page,'#1685d0'), remote=await fictionalPhoto(page,'#ce4535')
    photo(server,local);photo(studio,remote)
    await page.reload();await jasper(page)
    await installStudio(app,studio);await app.evaluate(()=>{(globalThis as any).studioAttempts=1})
    await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio',stayInPicker:true}),base)
    const id=(await page.evaluate(()=>window.hq.call('gatewayList',undefined))).gateways.find(g=>g.name==='Studio')!.id
    await page.evaluate(()=>window.hq.call('gatewayTabs',{enabled:true}))
    await page.locator('.side-footer .gateway-menu').click()
    await page.getByRole('menuitemradio',{name:'All Gateways',exact:true}).click()
    const away=page.locator('#bot-list').getByRole('region',{name:'Studio',exact:true})
    const remoteButton=away.getByRole('button',{name:'Jasper · Studio',exact:true})
    await expect(remoteButton).toBeVisible()
    await expect.poll(()=>studio.calls.filter(c=>c.method==='profiles.get_asset').length).toBe(1)
    const drawingBox=await remoteButton.boundingBox()
    await expect(remoteButton.locator('img.face')).toHaveCount(0)
    releasePicture()
    await expect(remoteButton.locator('img.face')).toBeVisible()
    expect(await remoteButton.boundingBox()).toEqual(drawingBox)
    const remoteSelector='#bot-list section[aria-label="Studio"] img.face'
    expect(await pixels(page,remoteSelector)).toEqual([206,69,53,255])
    expect(await pixels(page,'#bot-list section[aria-label="This Mac"] button[aria-label="Jasper · This Mac"] img.face')).toEqual([22,133,208,255])
    const homeAssetReads=server.calls.filter(c=>c.method==='profiles.get_asset').length
    await remoteButton.click()
    await expect(page.locator('.chat-title img.face')).toBeVisible()
    expect(await pixels(page,'.chat-title img.face')).toEqual([206,69,53,255])
    expect(server.calls.filter(c=>c.method==='profiles.get_asset')).toHaveLength(homeAssetReads)
    expect(studio.calls.filter(c=>c.method==='profiles.get_asset')).toHaveLength(1)
    const sections=await page.evaluate(()=>window.hq.call('gatewayDirectory',{refresh:false}))
    expect(JSON.stringify(sections)).not.toMatch(/data:image|blob:|avatar|fixture-access/)
    // Exact offered target checks; credentials/methods/assets are never input.
    const offers=await page.evaluate(()=>window.hq.call('gatewayBrowse',{action:'start',view:'photo-boundary'}))
    expect(offers.sections!.find(s=>s.id===id)!.bots).toHaveLength(1)
    expect(JSON.stringify(offers.sections)).not.toMatch(/data:image|blob:|avatar|fixture-access/)
    const row=offers.sections!.find(s=>s.id===id)!.bots[0].row
    for(const target of [{id:'wrong',profile:'jasper'},{id,profile:'wrong'}])
      await expect(page.evaluate(({target,row})=>window.hq.call('gatewayBrowse',{action:'portrait',view:'photo-boundary',row,...target}),{target,row})).rejects.toThrow()
    await expect(page.evaluate(({id,row})=>window.hq.call('gatewayBrowse',{action:'portrait',view:'photo-boundary',row,id,profile:'jasper',asset:'secret'} as never),{id,row})).rejects.toThrow()
    await page.evaluate(()=>window.hq.call('gatewayBrowse',{action:'stop',view:'photo-boundary'}))
    // Restore the presentation's live broker after the deliberate boundary test.
    await page.locator('.side-footer .gateway-menu').click();await page.getByRole('menuitemradio',{name:'This Mac',exact:true}).click()
    await page.locator('.side-footer .gateway-menu').click();await page.getByRole('menuitemradio',{name:'All Gateways',exact:true}).click()
    await remoteButton.click()
    for(const colorScheme of ['light','dark'] as const) {
      await resize(1440,900);await page.emulateMedia({colorScheme,reducedMotion:'reduce'})
      await expect(remoteButton.locator('img.face')).toBeVisible()
      await expect(page.locator('.chat-title img.face')).toBeVisible()
      await page.mouse.move(7,40);await page.screenshot({path:info.outputPath(`remote-${colorScheme}.png`),animations:'disabled'})
      await resize(520,500)
      await page.screenshot({path:info.outputPath(`remote-compact-header-${colorScheme}.png`),animations:'disabled'})
      await page.getByRole('button',{name:'Chat',exact:true}).click()
      await expect(remoteButton.locator('img.face')).toBeVisible()
      await page.screenshot({path:info.outputPath(`remote-compact-list-${colorScheme}.png`),animations:'disabled'})
      await remoteButton.click()
    }
    await resize(1440,900)
    const changed=await fictionalPhoto(page,'#7954bb');photo(studio,changed)
    await page.evaluate(()=>window.hq.call('gatewayDirectory',{refresh:true}))
    await expect.poll(()=>pixels(page,remoteSelector)).toEqual([121,84,187,255])
    await remoteButton.click()
    await expect.poll(()=>pixels(page,'.chat-title img.face')).toEqual([121,84,187,255])
    // Establish a saved member before testing stale-grant non-fallthrough.
    await page.evaluate(()=>window.hq.call('linkedBots',{refresh:true}))
    await page.evaluate(id=>window.hq.call('linkedBots',{refresh:true,source:id}),id)
    await page.evaluate(id=>window.hq.call('linkedBots',{change:{id,profile:'jasper',enabled:true}}),id)
    await expect(page.evaluate(({id,row})=>window.hq.call('gatewayBrowse',{action:'portrait',view:'photo-boundary',row,id,profile:'jasper'}),{id,row})).rejects.toThrow()
    await page.locator('.side-footer .gateway-menu').click();await page.getByRole('menuitemradio',{name:'This Mac',exact:true}).click()
    await page.reload();await jasper(page)
    // Visible saved links retain a narrow directory, even with no owner window.
    const savedImage=page.locator('.bot-entry.linked-bot img.face').first()
    await expect(savedImage).toBeVisible()
    expect(await app.windows()).toHaveLength(1)
    // Replacing that directory with the owning window must not swap pictures.
    await page.evaluate(id=>window.hq.call('gatewayUse',{id}),id)
    await expect.poll(()=>app.windows().length).toBe(2)
    const owner=app.windows().find(p=>p!==page)!
    await jasper(owner)
    await expect(owner.locator('.chat-title img.face')).toBeVisible()
    await expect(savedImage).toBeVisible()
    expect(JSON.stringify((await page.evaluate(()=>window.hq.call('linkedBots',{}))).sources)).not.toMatch(/data:image|blob:|avatar/)
    // A disconnected socket alone is transient: the fixture otherwise accepts
    // authenticated reconnects and serves avatars even with offline=true.
    studio.offline=true
    studio.gateway.on('connection',socket=>{if(studio.offline)socket.terminate()})
    for(const socket of studio.gateway.clients)socket.terminate()
    const savedRow=page.locator('.bot-entry.linked-bot').filter({hasText:'Studio'})
    await expect(savedRow).toBeVisible()
    await expect(savedRow.locator('img.face')).toHaveCount(0)
    await expect(savedRow.locator('.face:not(img)')).toBeVisible()
    await page.evaluate(()=>new Promise<void>(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve()))))
    await expect(savedRow.locator('img.face')).toHaveCount(0)
    await page.screenshot({path:info.outputPath('remote-offline-fallback.png'),animations:'disabled'})
    expect(await pixels(page,'.chat-title img.face')).toEqual([22,133,208,255])
    expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
    expect(studio.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
  } finally {for(const socket of studio.gateway.clients)socket.terminate();studio.gateway.close()}
})
