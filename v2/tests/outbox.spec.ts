import { expect, jasper, test } from './support/fixture'

test.use({ withAgent: true })

type Studio = Parameters<Parameters<typeof test>[2]>[0]['hq']
const sent = (hq: Studio) =>
  hq.server.calls.filter((c) => c.method === 'prompt.submit').map((c) => String(c.params.text))
async function goOffline({ page, server }: Studio) {
  await expect
    .poll(() => page.evaluate(async () => (await window.hq.call('recentChats', undefined))?.selected))
    .toBe('jasper::')
  server.offline = true
  await page.reload()
  await expect(page.getByRole('button', { name: 'Offline · Reconnect' })).toBeEnabled()
}
async function queue({ page }: Studio, text: string) {
  await page.locator('#composer').fill(text)
  await page.locator('#composer').press('Enter')
  await expect(page.locator('#composer')).toHaveValue('')
}

test('messages written offline wait in order and send once after reconnecting', async ({ hq }) => {
  const { page, server } = hq
  await jasper(page)
  await goOffline(hq)
  const list = page.getByRole('region', { name: 'Queued messages' })
  await queue(hq, 'First offline note')
  await expect(list.getByRole('status')).toHaveText('Queued')
  await page.locator('#composer').evaluate((el) => {
    const data = new DataTransfer()
    data.items.add(new File(['plan'], 'plan.txt', { type: 'text/plain' }))
    el.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }))
  })
  await expect(page.locator('.attachment-tray .file-chip')).toHaveCount(1)
  await queue(hq, 'Second offline note')
  await expect(page.locator('.attachment-tray .file-chip')).toHaveCount(0)
  await queue(hq, 'Cancel this note')
  await expect(list.getByRole('status')).toHaveText('3 Queued')
  await expect(list).toContainText('Second offline note · plan.txt')
  await list.getByRole('button', { name: 'Cancel queued message' }).last().click()
  await list.getByRole('button', { name: 'Edit queued message' }).first().click()
  await list.getByRole('textbox', { name: 'Queued message' }).fill('First note, edited')
  await list.getByRole('textbox', { name: 'Queued message' }).press('Enter')
  await expect(list).toContainText('First note, edited')
  await list.getByRole('button', { name: 'Resume' }).click()
  expect(sent(hq)).toEqual([])

  await page.locator('#composer').fill('Still writing')
  server.offline = false
  await page.locator('.offline-toast').click()
  await expect(list).toHaveCount(0, { timeout: 20_000 })
  await expect.poll(() => sent(hq).length).toBe(2)
  expect(sent(hq)[0]).toBe('First note, edited')
  expect(sent(hq)[1]).toContain('Second offline note')
  await expect(page.locator('#composer')).toHaveValue('Still writing')
  // Nothing goes out a second time on the next refresh.
  await page.reload()
  await expect(page.locator('.cached-chat')).toHaveCount(0)
  await expect(page.locator('#composer')).toHaveValue('Still writing')
  expect(sent(hq)).toHaveLength(2)
})

test('own waiting: relaunch continues without Resume, a refusal holds the rest across restart', async ({ hq }) => {
  await jasper(hq.page)
  await goOffline(hq)
  await queue(hq, 'Held note one')
  await queue(hq, 'Held note two')
  hq.server.offline = false
  hq.server.failNext = true
  const restarted = await hq.relaunch()
  await expect.poll(()=>sent(restarted)).toEqual(['Held note one'])
  await expect.poll(()=>restarted.page.evaluate(()=>window.hq.call('outbox',{action:'list'}).then(rows=>rows.map(r=>r.paused)))).toEqual([true])
  const next = await restarted.relaunch()
  await next.page.locator('.bot-button[data-profile="jasper"]').click()
  const list = next.page.getByRole('region', { name: 'Queued messages' })
  await expect(list.getByRole('status')).toHaveText('Queue Paused')
  await expect(list).toContainText('Held note two')
  expect(sent(next)).toEqual(['Held note one'])
  await list.getByRole('button', { name: 'Resume' }).click()
  await expect(list).toHaveCount(0)
  await expect.poll(() => sent(next)).toEqual(['Held note one', 'Held note two'])
})

test('a reply written offline still names the message it answers', async ({ hq }) => {
  const { page, server } = hq
  await jasper(page)
  await goOffline(hq)
  await page.locator('[data-mid="row:11"] .bubble').focus()
  await page.keyboard.press('Shift+F10')
  await page.getByRole('menuitem', { name: 'Reply', exact: true }).click()
  await expect(page.locator('.quote-preview')).toBeVisible()
  await queue(hq, 'How many copies?')
  await expect(page.locator('.quote-preview')).toHaveCount(0)
  server.offline = false
  await page.locator('.offline-toast').click()
  await expect
    .poll(() => server.calls.find((c) => c.method === 'prompt.submit')?.params, { timeout: 20_000 })
    .toMatchObject({ text: 'How many copies?', reply_to: { author: 'assistant', row_id: 11 } })
})

for (const mode of ['busy','pause','changed','upload'])
test(`own waiting: ${mode} on quit`,async ({hq})=>{
  test.setTimeout(90000)
  const {page,server}=hq
  await jasper(page)
  await goOffline(hq)
  let held = mode==='upload', uploads=0
  const original=server.answer.bind(server)
  if (held) {
    await page.locator('#composer').evaluate(el=>{
      const data=new DataTransfer()
      data.items.add(new File([Uint8Array.from(atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='),c=>c.charCodeAt(0))],'sketch.png',{type:'image/png'}))
      el.dispatchEvent(new ClipboardEvent('paste',{clipboardData:data,bubbles:true,cancelable:true}))
    })
    await expect(page.locator('.attachment-tray .file-chip')).toHaveCount(1)
    server.answer=(profile,method,p)=>{
      if(method==='image.attach_bytes') { uploads++; if(held) return new Promise(()=>{}) }
      return original(profile,method,p)
    }
  }
  await queue(hq,'First note'); await queue(hq,'Second note')
  const rows=(s:Studio)=>s.page.evaluate(()=>window.hq.call('outbox',{action:'list'}))
  const before=await rows(hq)
  expect(before.map(i=>i.paused)).toEqual([false,false])
  if(mode==='pause') await page.evaluate(()=>window.hq.call('outbox',{action:'pause',profile:'jasper',key:'jasper::'}))
  if(mode==='busy') server.active.set('jasper-main','previous')
  if(mode==='changed') {
    server.titles.set('jasper-main','Previous')
    server.threads.set('jasper-new',[]);server.titles.set('jasper-new','Bot Chat')
  }
  server.offline=false
  if(held) {
    await page.locator('.offline-toast').click()
    await expect.poll(()=>uploads,{timeout:20000}).toBeGreaterThan(0)
    await expect.poll(async()=>(await rows(hq)).map(r=>r.text)).toEqual(['Second note'])
    held=false
  }
  expect(sent(hq)).toEqual([])
  const start = server.calls.length
  const next=await hq.relaunch()
  // Before the live roster, list also says paused for every marked row.
  // Do not change the fixture back until the new primary has actually been checked.
  if (mode==='changed' || mode==='busy') {
    const asked = (method:string) => server.calls.slice(start).some(c=>c.profile==='jasper' && c.method===method &&
      (method!=='session.list' || c.params.title==='Bot Chat'))
    await expect.poll(()=>asked('session.resume') && (mode==='busy' || asked('session.list'))).toBe(true)
  }
  if(mode==='busy') server.complete('jasper','Ready')
  if(mode==='changed'||mode==='pause') {
    await expect.poll(async()=>(await rows(next)).map(i=>i.paused)).toEqual([true,true])
    if(mode==='changed') { server.titles.delete('jasper-main');server.threads.delete('jasper-new') }
    const again=await next.relaunch()
    await again.page.waitForTimeout(2500)
    expect((await rows(again)).map(i=>i.paused)).toEqual([true,true]);expect(sent(again)).toEqual([])
    return
  }
  await expect.poll(()=>sent(next),{timeout:20000}).toEqual(['First note','Second note'])
  const writes=()=>server.calls.filter(c=>c.method==='prompt.submit')
  expect(writes().map(c=>c.params.input_id)).toEqual(before.map(i=>i.id))
  expect(writes().map(c=>c.params.session_id)).toEqual(['jasper-main','jasper-main'])
  if(mode==='upload') expect(writes()[0].params.attachments).toHaveLength(1)
  const again=await next.relaunch();await again.page.waitForTimeout(2000)
  expect(await rows(again)).toEqual([]);expect(sent(again)).toHaveLength(2);expect(server.authority.executions).toBe(2)
})


test('own waiting: Stop before the queue reaches the renderer still pauses it on disk',async ({hq})=>{
  await jasper(hq.page)
  const paused = await hq.page.evaluate(async()=>{
    const profile='jasper', session='jasper-main'
    await window.hq.call('outbox',{action:'add',profile,session,key:'jasper::',id:'to-stop',text:'Keep this here',files:[]})
    await window.hq.rpc(profile,'session.interrupt',{session_id:session,execution_generation:1,hold_queue:true})
    return window.hq.call('outbox',{action:'list'})
  })
  expect(paused.map(row=>row.paused)).toEqual([true])
  const again=await hq.relaunch()
  await again.page.waitForTimeout(2000)
  expect((await again.page.evaluate(()=>window.hq.call('outbox',{action:'list'}))).map(row=>row.paused)).toEqual([true])
  expect(sent(again)).toEqual([])
})
