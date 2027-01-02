import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

test('presentation is independent in two windows, leaving keeps participation, global off clears restore state',async({hq})=>{
  const {app,page}=hq,studio=new Fixture()
  test.setTimeout(120000)
  const all=/^All Gateways$/
  const state=(p:typeof page)=>p.evaluate(()=>window.hq.call('gatewayTabs',{}))
  try{
    await jasper(page);await page.locator('#composer').fill('Window A draft')
    await installStudio(app,studio);await app.evaluate(()=>{(globalThis as any).studioAttempts=1})
    await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio'}),base)
    await expect.poll(()=>app.windows().length).toBe(2)
    const remote=app.windows().find(p=>p!==page)!
    await jasper(remote);await remote.locator('#composer').fill('Window B draft')
    const id=(await state(remote)).id
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await page.locator('.side-top .page-heading button').click()
    await expect(page.getByRole('menuitemradio',{name:all})).toHaveText('All Gateways')
    await page.getByRole('menuitemradio',{name:all}).click()
    await expect.poll(async()=>!!(await state(page)).presentation).toBe(true)
    await expect.poll(async()=>!!(await state(remote)).enabled).toBe(true)
    expect((await state(remote)).presentation).toBe(false)
    await expect(remote.locator('#composer')).toHaveValue('Window B draft')
    await page.locator('#bot-list').getByRole('region',{name:'Studio',exact:true}).getByRole('button',{name:'Jasper · Studio',exact:true}).click()
    await expect(page.locator('#linked-composer')).toBeEnabled()
    await expect(remote.locator('#composer')).toHaveValue('Window B draft')
    await expect(page.locator('.all-gateway-chat .chat-name')).toHaveText('Jasper · Studio')
    expect(app.windows()).toHaveLength(2)
    await remote.locator('.side-footer .gateway-menu').click()
    await remote.getByRole('menuitemradio',{name:all}).click()
    await expect.poll(async()=>!!(await state(remote)).presentation).toBe(true)
    await remote.locator('.side-top .page-heading button').click()
    await remote.getByRole('menuitemradio',{name:'Studio',exact:true}).click()
    await expect.poll(async()=>!!(await state(remote)).presentation).toBe(false)
    expect((await state(page)).presentation).toBe(true)
    expect((await state(remote)).enabled).toBe(true)
    await remote.evaluate(()=>window.hq.call('gatewayTabs',{enabled:false}))
    await expect.poll(async()=>!!(await state(page)).presentation).toBe(false)
    await expect(page.locator('#composer')).toHaveValue('Window A draft')
    await expect(remote.locator('#composer')).toHaveValue('Window B draft')
    // Enter only B, then recreate the process: A must remain in its own view.
    await remote.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    await remote.locator('.side-footer .gateway-menu').click()
    await remote.getByRole('menuitemradio',{name:all}).click()
    await expect.poll(async()=>!!(await state(remote)).presentation).toBe(true)
    expect((await state(page)).presentation).toBe(false)
    const restored=await hq.relaunch()
    await restored.page.evaluate(()=>window.hq.call('gatewayUse',{id:''}))
    await restored.page.evaluate(id=>window.hq.call('gatewayUse',{id}),id)
    await expect.poll(()=>restored.app.windows().length).toBe(2)
    const found=await Promise.all(restored.app.windows().map(async p=>({p,s:await state(p)})))
    const a=found.find(x=>x.s.id==='')!,b=found.find(x=>x.s.id===id)!
    expect(a.s.presentation).toBe(false);expect(b.s.presentation).toBe(true)
    expect(a.s.enabled).toBe(true);expect(b.s.enabled).toBe(true)
    await expect(b.p.locator('.side-top .page-heading button')).toContainText('All Gateways')
    await expect(a.p.locator('#composer')).toHaveValue('Window A draft')
  }finally{for(const socket of studio.gateway.clients)socket.terminate();studio.gateway.close()}
})
