import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

test('All Gateways New Chat asks for the owning gateway before changing a conversation',async({hq:{app,page,server}})=>{
  const studio=new Fixture()
  studio.profiles=studio.profiles.filter(p=>p.name==='jasper')
  try{
    await jasper(page)
    await page.locator('#composer').fill('Keep this host draft.')
    await installStudio(app,studio)
    await app.evaluate(()=>{(globalThis as any).studioAttempts=1})
    await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio',stayInPicker:true}),base)
    await page.evaluate(() => window.hq.call('gatewayTabs', {enabled:true}))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio',{name:/^All Gateways/}).click()
    const before=await app.evaluate(({BrowserWindow})=>BrowserWindow.getAllWindows().map(w=>w.id))
    const creates=()=>[server.calls.filter(c=>c.method==='session.create').length,studio.calls.filter(c=>c.method==='session.create').length]
    const count=creates()
    await page.getByRole('button',{name:'Start chat in a tab',exact:true}).press('Enter')
    const picker=page.getByRole('dialog',{name:'New Chat With…',exact:true})
    await expect(picker).toBeVisible()
    await expect(picker.getByRole('button',{name:'Jasper · This Mac · @jasper',exact:true})).toBeVisible()
    await expect(picker.getByRole('button',{name:'Jasper · Studio · @jasper',exact:true})).toBeVisible()
    await picker.getByRole('button',{name:'Jasper · Studio · @jasper',exact:true}).press('Enter')
    expect(creates()).toEqual(count)
    await page.keyboard.press('Escape')
    await expect(picker).toHaveCount(0)
    await expect(page.locator('#composer')).toHaveValue('Keep this host draft.')
    expect(creates()).toEqual(count)
    expect(await app.evaluate(({BrowserWindow})=>BrowserWindow.getAllWindows().map(w=>w.id))).toEqual(before)
  }finally{
    for(const socket of studio.gateway.clients)socket.terminate()
    studio.gateway.close()
  }
})
