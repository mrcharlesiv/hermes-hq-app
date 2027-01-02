import { writeFile } from 'node:fs/promises'
import { expect, Fixture, jasper, test } from './support/fixture'
import { installStudio } from './support/studio'

// A valid Cloud address is necessary to exercise CloudSleep's real host matching.
const base='https://portrait.agents.nousresearch.com'

test('saved-link portrait availability settles without renewal loops and quits promptly', async ({hq},info)=>{
  test.setTimeout(120000)
  const {app,page}=hq
  const studio=new Fixture()
  studio.profiles=studio.profiles.filter(p=>p.name==='jasper')
  const answer=studio.answer.bind(studio)
  let holdRoster=false
  const rosterReleases:(()=>void)[]=[]
  studio.answer=(profile,method,params)=>holdRoster && method==='profiles.list'
    ? new Promise(resolve=>rosterReleases.push(()=>resolve(answer(profile,method,params))))
    : answer(profile,method,params)
  const receipt:Record<string,unknown>={}
  try {
    await app.evaluate(()=>{Object.assign(globalThis,{portraitLoopback:globalThis.fetch})})
    const image=await page.evaluate(()=>{const canvas=document.createElement('canvas');canvas.width=canvas.height=96;const pen=canvas.getContext('2d')!;pen.fillStyle='#8855bb';pen.fillRect(0,0,96,96);return canvas.toDataURL()})
    const bot=studio.profiles[0];bot.has_avatar=true;bot.ui_meta['hermes-bots'].imageKind='photo'
    studio.avatars.set('jasper',image)
    await installStudio(app,studio,false,base)
    await app.evaluate(()=>{(globalThis as any).studioAttempts=1})
    await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio'}),base)
    await expect.poll(()=>app.windows().length).toBe(2)
    const owner=app.windows().find(p=>p!==page)!
    await jasper(owner);await jasper(page)
    const id=(await page.evaluate(()=>window.hq.call('gatewayList',undefined))).gateways.find(g=>g.name==='Studio')!.id
    // The picker installs the saved membership in the renderer as well as main.
    await page.getByRole('button',{name:'Search',exact:true}).click()
    const search=page.getByRole('dialog',{name:'Search'}).getByRole('combobox')
    await search.fill('Add Bots from gateways');await search.press('Enter')
    const picker=page.getByRole('dialog',{name:'Add Bots from gateways'})
    await picker.getByRole('switch',{name:/Jasper.*Studio/}).click()
    await picker.getByRole('button',{name:'Done',exact:true}).click()
    const row=page.locator('.bot-entry.linked-bot').filter({hasText:'Studio'})
    // A linked row below the host's Bots is mounted but not yet fetching.
    await row.scrollIntoViewIfNeeded()
    await expect(row).toBeInViewport()
    await expect(row.locator('img.face')).toBeVisible()
    await app.evaluate(({ipcMain,app,BrowserWindow})=>{
      const counts={requests:0,events:0,stops:0}
      Object.assign(globalThis,{portraitCounts:counts})
      const handler=(ipcMain as any)._invokeHandlers.get('hq:call')
      ipcMain.removeHandler('hq:call')
      ipcMain.handle('hq:call',(event,key,payload)=>{
        if(key==='gatewayBrowse') {
          if(payload.action==='portrait')counts.requests++
          if(payload.action==='portraitStop')counts.stops++
        }
        return handler(event,key,payload)
      })
      const wrap=(web:Electron.WebContents)=>{
        const send=web.send.bind(web)
        web.send=(channel,...args)=>{
          if(channel==='hq:event' && args[0]?.kind==='gatewayPortraitChanged')counts.events++
          return send(channel,...args)
        }
      }
      BrowserWindow.getAllWindows().forEach(w=>wrap(w.webContents))
      app.on('web-contents-created',(_event,web)=>wrap(web))
    })
    const counts=async()=>({
      ...await app.evaluate(()=>(globalThis as any).portraitCounts as {requests:number;events:number;stops:number}),
      assets:studio.calls.filter(call=>call.method==='profiles.get_asset' && call.params.name==='jasper').length,
    })
    const idle=async(state:string)=>{
      // Fixed observation windows measure event rates, not readiness or retry a failed assertion.
      await page.waitForTimeout(1000)
      const before=await counts()
      await page.waitForTimeout(1500)
      const after=await counts()
      receipt[state]={before,after,delta:{requests:after.requests-before.requests,events:after.events-before.events,
        stops:after.stops-before.stops,assets:after.assets-before.assets}}
      console.log('PORTRAIT_IDLE_COUNTS',state,JSON.stringify(receipt[state]))
      expect(after).toEqual(before)
      return after
    }
    const open=await idle('open')
    // Lose the actual owner's sockets, not its identity or saved membership.
    // The picture must disappear and come back via a fresh authenticated read.
    for(const socket of studio.gateway.clients)socket.terminate()
    await expect(row.locator('.face:not(img)')).toBeVisible()
    await expect(row.locator('img.face')).toBeVisible({timeout:15000})
    const recovered=await idle('reconnected')
    expect(recovered.assets).toBeGreaterThan(open.assets)
    expect(recovered.requests).toBeGreaterThan(open.requests)
    expect(recovered.requests-open.requests).toBeLessThanOrEqual(8)
    await owner.close()
    await expect.poll(()=>app.windows().length).toBe(1)
    await idle('closed')
    // Real CloudSleep updates via a fully fictional Portal, never a production test hook.
    await app.evaluate(({shell},address)=>{
      const old=globalThis.fetch
      const loopback=(globalThis as any).portraitLoopback as typeof fetch
      const g=globalThis as any;g.portraitCloudStatus='running'
      shell.openExternal=async raw=>{
        const url=new URL(raw)
        if(url.origin!=='https://portal.nousresearch.com')throw Error('Unexpected fictional Portal destination')
        const callback=new URL(url.searchParams.get('redirect_uri')!)
        if(callback.hostname!=='127.0.0.1')throw Error('Non-local fixture callback')
        callback.searchParams.set('state',url.searchParams.get('state')!)
        callback.searchParams.set('code','fictional-portrait-code')
        await loopback(callback)
      }
      globalThis.fetch=async(input,init)=>{
        const url=new URL(input instanceof Request?input.url:input)
        if(url.origin!=='https://portal.nousresearch.com')return old(input,init)
        if(url.pathname==='/api/oauth/register')return Response.json({client_id:'fictional-portrait-client'})
        if(url.pathname==='/api/oauth/token')return Response.json({access_token:'fictional-portrait-token',refresh_token:'fictional-portrait-refresh',expires_in:3600})
        if(url.pathname!=='/mcp')throw Error('Unexpected fictional Portal route')
        const {id,method,params}=JSON.parse(String(init?.body))
        const respond=(result:unknown)=>Response.json({jsonrpc:'2.0',id,result},{headers:{'mcp-session-id':'fictional-portrait-session'}})
        if(method==='initialize')return respond({protocolVersion:'2025-06-18'})
        if(method==='notifications/initialized')return new Response(null,{status:202})
        if(method==='tools/list')return respond({tools:[{name:'agents',inputSchema:{properties:{action:{enum:['list','cost_estimate']}}}}]})
        if(method==='tools/call' && params.name==='agents')return respond({structuredContent:params.arguments.action==='cost_estimate'?{monthly:1}:{agents:[{id:'portrait-agent',name:'Studio',status:g.portraitCloudStatus,dashboardUrl:address}]}})
        throw Error('Unexpected fictional Portal operation')
      }
    },base)
    await page.evaluate(()=>window.hq.call('cloud',{kind:'login'}))
    await app.evaluate(()=>{(globalThis as any).portraitCloudStatus='sleeping'})
    const asleep=await page.evaluate(()=>window.hq.call('cloud',{kind:'list'}))
    expect(asleep.agents[0].address).toBe(base)
    expect(asleep.agents[0].status).toBe('sleeping')
    expect((await page.evaluate(()=>window.hq.call('gatewayDirectory',{refresh:false}))).find(s=>s.id===id)?.sleeping).toBe(true)
    await idle('sleeping')
    holdRoster=true
    await app.evaluate(()=>{(globalThis as any).portraitCloudStatus='running'})
    await page.evaluate(()=>window.hq.call('cloud',{kind:'list'}))
    await expect.poll(()=>rosterReleases.length).toBeGreaterThan(0)
    await idle('reconnecting')
    holdRoster=false;rosterReleases.splice(0).forEach(release=>release())
    await expect(row.locator('img.face')).toBeVisible()
    studio.offline=true
    studio.gateway.on('connection',socket=>{if(studio.offline)socket.terminate()})
    for(const socket of studio.gateway.clients)socket.terminate()
    await idle('offline')
    await expect(row).toBeVisible()
    await expect(row.locator('img.face')).toHaveCount(0)
    await page.evaluate(id=>window.hq.call('gatewayRemove',{id}),id)
    await idle('removed')
    receipt.quiet=await app.evaluate(({BrowserWindow})=>({loaded:!!process.env.Q_ELECTRON_QUIET_LOADED,windows:BrowserWindow.getAllWindows().map(w=>({opacity:w.getOpacity(),focusable:w.isFocusable(),focused:w.isFocused()}))}))
    const started=Date.now()
    await app.close()
    receipt.quitMs=Date.now()-started
    console.log('PORTRAIT_QUIT_MS',receipt.quitMs)
    expect(receipt.quitMs).toBeLessThan(5000)
  } finally {
    holdRoster=false;rosterReleases.splice(0).forEach(release=>release())
    await writeFile(info.outputPath('portrait-lifetime-counts.json'),JSON.stringify(receipt,null,2))
    for(const socket of studio.gateway.clients)socket.terminate()
    studio.gateway.close()
  }
})
