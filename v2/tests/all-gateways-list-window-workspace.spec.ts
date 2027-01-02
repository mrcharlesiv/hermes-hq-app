import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

test('All Gateways preferences belong to each owning window; read-only sources cannot create chats',async({hq})=>{
  const {app,page}=hq
  const studio=new Fixture()
  try{
    await jasper(page)
    await installStudio(app,studio)
    await app.evaluate(()=>{(globalThis as any).studioAttempts=1})
    await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio'}),base)
    await expect.poll(()=>app.windows().length).toBe(2)
    const remote=app.windows().find(w=>w!==page)!
    await jasper(remote)
    await page.evaluate(() => window.hq.call('gatewayTabs', {enabled:true}))
    for(const window of [page,remote]){
      await window.locator('.side-top .page-heading button').click()
      await window.getByRole('menuitemradio',{name:/^All Gateways/}).click()
    }
    await page.getByRole('button',{name:'Filter and sort Bots',exact:true}).click()
    await page.getByRole('menuitem',{name:'Group by',exact:true}).press('ArrowRight')
    await page.getByRole('menuitemradio',{name:'None',exact:true}).press('Enter')
    await expect(page.locator('.all-gateway-subheading')).toHaveCount(0)
    await expect(remote.locator('.all-gateway-subheading').first()).toBeVisible()
    await page.reload()
    await expect(page.locator('.side-top .page-heading button')).toContainText('All Gateways')
    await expect(page.locator('.all-gateway-subheading')).toHaveCount(0)
    await remote.reload()
    await expect(remote.locator('.all-gateway-subheading').first()).toBeVisible()
    await remote.evaluate(()=>window.hq.call('gatewayReadOnly',{enabled:true}))
    await page.getByRole('button',{name:'Start chat in a tab',exact:true}).click()
    const picker=page.getByRole('dialog',{name:'New Chat With…',exact:true})
    await picker.getByRole('button',{name:'Jasper · Studio · @jasper',exact:true}).click()
    const creates=studio.calls.filter(c=>c.method==='session.create').length
    await picker.getByRole('button',{name:'New Chat',exact:true}).click()
    await expect(page.locator('.all-gateway-chat')).toContainText('read-only')
    await expect(page.locator('#linked-composer')).toBeDisabled()
    expect(studio.calls.filter(c=>c.method==='session.create')).toHaveLength(creates)
    expect(app.windows()).toHaveLength(2)
  }finally{
    for(const socket of studio.gateway.clients)socket.terminate()
    studio.gateway.close()
  }
})
