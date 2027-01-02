import {test,expect,Fixture} from './support/fixture'
import {base,installStudio} from './support/studio'
import {quoteSubmission} from '../src/shared/quoteProvenance'
import {quoteCandidates} from '../src/shared/selectionQuotes'

test('linked quote policies use only the owning gateway transcript and survive reopening',async({hq:{app,page,server}},info)=>{
  const studio=new Fixture()
  try {
    const hostOnly='A phrase present only on the host gateway.'
    server.threads.get('jasper-main')!.push({role:'assistant',content:hostOnly,text:hostOnly,row_id:100})
    const generated='> Source quote from a second device.\n\nRemote compact answer.'
    const source=studio.threads.get('jasper-main')!
    source.push({role:'assistant',content:'The shop uses linen.',text:'The shop uses linen.',row_id:100},
      {role:'user',content:'> The shop uses linen.\n\nRemote legacy match.',row_id:101},
      {role:'user',content:'> '+hostOnly+'\n\nRemote legacy has no source.',row_id:102},
      {role:'user',content:generated,row_id:103,display_metadata:{submission_id:quoteSubmission('00000000-0000-4000-8000-000000000001',generated,quoteCandidates(generated))}})
    await installStudio(app,studio)
    await app.evaluate(()=>{(globalThis as typeof globalThis & {studioAttempts:number}).studioAttempts=1})
    await page.locator('.bot-button[data-profile="jasper"]').click()
    await page.locator('#composer').fill('Keep the host draft.')
    await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio'}),base)
    await expect.poll(()=>app.windows().length).toBe(2)
    await page.getByRole('button',{name:'Create chat or group',exact:true}).click()
    await page.getByRole('menuitem',{name:'Add Bots from gateways',exact:true}).click()
    const picker=page.getByRole('dialog',{name:'Add Bots from gateways'})
    await picker.getByRole('switch',{name:'Jasper · @jasper · Studio',exact:true}).click()
    await picker.getByRole('button',{name:'Done',exact:true}).click()
    const link=page.getByTitle('Jasper · @jasper · Studio',{exact:true})
    await link.click()
    const chat=page.getByRole('dialog',{name:'Jasper · Main chat'})
    const row=(words:string)=>chat.locator('.message.user').filter({hasText:words}).last()
    await expect(row('Remote legacy match.').locator('.compact-quote')).toHaveCount(1)
    await expect(row('Remote legacy has no source.').locator('.compact-quote')).toHaveCount(0)
    await expect(row('Remote compact answer.').locator('.compact-quote')).toHaveCount(1)
    const typed='> The shop uses linen.\n\nLinked typed answer.'
    await chat.getByRole('textbox').fill(typed)
    await chat.getByRole('button',{name:'Send message',exact:true}).click()
    await expect(row('Linked typed answer.').locator('.compact-quote')).toHaveCount(0)
    await expect(row('Linked typed answer.').locator('.user-content blockquote')).toHaveText('The shop uses linen.')
    await expect.poll(()=>studio.calls.filter(c=>c.method==='prompt.submit').length).toBe(1)
    expect(studio.calls.find(c=>c.method==='prompt.submit')?.params.text).toBe(typed)
    expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
    await page.keyboard.press('Escape')
    await expect(page.locator('#composer')).toHaveValue('Keep the host draft.')
    await page.reload();await link.click()
    await expect(row('Remote compact answer.').locator('.compact-quote')).toHaveCount(1)
    await expect(row('Linked typed answer.').locator('.compact-quote')).toHaveCount(0)
    await expect(chat.locator('.compact-quote-author')).toHaveCount(0)
    for(const scheme of ['light','dark'] as const){
      await page.emulateMedia({colorScheme:scheme,reducedMotion:'reduce'})
      await row('Linked typed answer.').scrollIntoViewIfNeeded()
      await page.screenshot({path:info.outputPath('linked-provenance-'+scheme+'.png'),scale:'css'})
    }
  } finally {for(const socket of studio.gateway.clients)socket.terminate();studio.gateway.close()}
})
