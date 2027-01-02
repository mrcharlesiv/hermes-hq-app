import {expect,Fixture,jasper,test} from './support/fixture'
import {base,installStudio} from './support/studio'

test.skip(process.platform!=='darwin','All Gateways presentation uses the Mac tab strip')
for(const [locale,all,home,online,retry,offline,newTab] of [
  ['zh-CN','所有网关','这台 Mac','在线网关：2 / 2','重试','离线','在标签页中开始聊天'],
  ['zh-TW','所有閘道','這台 Mac','已連線閘道：2 / 2','再試一次','離線','在分頁中開始聊天'],
])test(locale+' localizes the per-window view without translating owner names or draft contents',async({hq:{app,page,resize}},info)=>{
  const studio=new Fixture()
  studio.profiles=studio.profiles.filter(p=>['jasper','tulip','atlas','orbit'].includes(p.name))
  const owner='Settings $&'
  try{
    await jasper(page)
    await page.locator('#composer').fill('Offline')
    await installStudio(app,studio)
    await app.evaluate(()=>{(globalThis as any).studioAttempts=1})
    await page.evaluate(({address,name})=>window.hq.call('gatewayAdd',{address,name,stayInPicker:true}),{address:base,name:owner})
    await page.addInitScript(tag=>Object.defineProperty(navigator,'languages',{value:[tag]}),locale)
    await page.reload()
    await expect(page.locator('#composer')).toHaveValue('Offline')
    await page.evaluate(() => window.hq.call('gatewayTabs', { enabled: true }))
    const heading=page.locator('.side-top .page-heading button')
    await heading.click()
    const choice=page.getByRole('menuitemradio',{name:new RegExp('^'+all)})
    await expect(choice).toHaveText(all)
    await choice.click()
    await expect(heading).toContainText(all)
    const own=page.locator('#bot-list').getByRole('region',{name:home,exact:true})
    const away=page.locator('#bot-list').getByRole('region',{name:owner,exact:true})
    await expect(own.getByRole('button',{name:'Jasper · '+home,exact:true})).toContainText('草稿：Offline')
    await expect(page.locator('.side-footer .gateway-menu')).toContainText(online)
    await away.getByRole('button',{name:'Jasper · '+owner,exact:true}).click()
    await expect(page.locator('#linked-composer')).toBeEnabled()
    await expect(page.locator('.all-gateway-chat .chat-name')).toHaveText('Jasper · '+owner)
    await page.locator('#linked-composer').fill('Settings $&')
    await page.getByRole('button',{name:newTab,exact:true}).click()
    const picker=page.getByRole('dialog',{name:locale==='zh-CN'?'发起聊天…':'開始聊天…',exact:true})
    await expect(picker).toBeVisible()
    await picker.getByRole('button',{name:'Jasper · '+owner+' · @jasper',exact:true}).click()
    await page.screenshot({path:info.outputPath(locale+'-picker.png')})
    await picker.getByRole('button',{name:'取消',exact:true}).click()
    await resize(520,500)
    await page.emulateMedia({colorScheme:'dark',reducedMotion:'reduce'})
    await page.screenshot({path:info.outputPath(locale+'-inline.png')})
    await resize(1230,840)
    studio.offline=true
    for(const socket of studio.gateway.clients)socket.terminate()
    await expect(away.locator('.bot-entry')).toHaveCount(0)
    await expect(away.getByRole('status')).toContainText(offline)
    await expect(away.getByRole('button',{name:retry,exact:true})).toBeVisible()
    await expect(page.locator('#linked-composer')).toHaveCount(0)
    await own.getByRole('button',{name:'Jasper · '+home,exact:true}).click()
    await expect(page.locator('#composer')).toHaveValue('Offline')
    await page.screenshot({path:info.outputPath(locale+'-offline.png')})
    expect(app.windows()).toHaveLength(1)
    expect(serverWrites(studio)).toBe(0)
  }finally{
    for(const socket of studio.gateway.clients)socket.terminate()
    studio.gateway.close()
  }
})
function serverWrites(studio:Fixture){return studio.calls.filter(c=>c.method==='prompt.submit').length}
