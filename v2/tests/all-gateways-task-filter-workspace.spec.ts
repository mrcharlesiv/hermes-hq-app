import {expect,Fixture,jasper,test} from './support/fixture'
import {base,installStudio} from './support/studio'

test.use({withTasks:'sample'})
test('Bots filter Off hides an existing task chat; All Gateways keeps the control and nests no task rows',async({hq:{app,page,server}},info)=>{
  const studio=new Fixture()
  try {
  await jasper(page)
  const name='Choose the finish for the prototype'
  await page.getByRole('navigation',{name:'Workspace'}).getByRole('button',{name:'More',exact:true}).click()
  await page.getByRole('group',{name:'More destinations'}).getByRole('button',{name:'Tasks',exact:true}).click()
  const tasks=page.getByRole('main',{name:'Tasks',exact:true})
  await tasks.getByRole('searchbox',{name:'Search all tasks'}).fill(name)
  await tasks.getByRole('button',{name:'Open '+name}).click()
  await tasks.getByRole('button',{name:'Ask Jasper',exact:true}).click()
  await expect(page.locator('#composer')).toHaveValue(/Choose the finish/)
  expect(server.hiddenGroupSessions.size).toBe(1)
  await page.getByRole('navigation',{name:'Workspace'}).getByRole('button',{name:'Chat',exact:true}).click()
  await jasper(page)
  const choose=async(mode:string)=>{
    await page.getByRole('button',{name:'Filter and sort Bots',exact:true}).click()
    await page.getByRole('menuitem',{name:'Chats under Bots',exact:true}).press('ArrowRight')
    await page.getByRole('menuitemradio',{name:mode,exact:true}).click()
  }
  await choose('Pinned + 5 recent')
  const row=page.locator('.bot-children').getByTitle('Task: '+name)
  await expect(row).toBeVisible()
  await page.screenshot({path:info.outputPath('task-chat-shown.png')})
  await choose('Pinned only')
  await expect(row).toHaveCount(0)
  await page.screenshot({path:info.outputPath('task-chat-off.png')})
  await installStudio(app,studio)
  await app.evaluate(()=>{(globalThis as any).studioAttempts=1})
  await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio',stayInPicker:true}),base)
  await page.evaluate(()=>window.hq.call('gatewayTabs',{enabled:true}))
  await page.locator('.side-footer .gateway-menu').click()
  await page.getByRole('menuitemradio',{name:'All Gateways',exact:true}).click()
  await expect(page.locator('#bot-list').getByRole('region',{name:'This Mac',exact:true})).toBeVisible()
  await expect(page.locator('#bot-list .bot-children')).toHaveCount(0)
  await expect(page.locator('#bot-list').getByTitle('Task: '+name)).toHaveCount(0)
  await page.getByRole('button',{name:'Filter and sort Bots',exact:true}).click()
  await expect(page.getByRole('menuitem',{name:'Chats under Bots',exact:true})).toBeVisible()
  await page.keyboard.press('Escape')
  await page.screenshot({path:info.outputPath('all-gateways-no-task-rows.png')})
  await page.locator('.side-footer .gateway-menu').click()
  await page.getByRole('menuitemradio',{name:'This Mac',exact:true}).click()
  await expect(row).toHaveCount(0)
  await page.screenshot({path:info.outputPath('single-gateway-off-restored.png')})
  expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
  } finally {
    for(const socket of studio.gateway.clients)socket.terminate()
    studio.gateway.close()
  }
})
