import { expect, test, jasper } from './support/fixture'
import { readFile, writeFile, readdir } from 'node:fs/promises'
import { join } from 'node:path'

test.use({withAgent:true})

for (const back of [false,true]) test(`a real accepted receipt survives a socket loss${back ? ' and a reconnect that is already back' : ''} on its way to the composer`, async ({hq:{app,page,server}}) => {
  await jasper(page)
  // Hold only the return leg. Main must journal, submit and receive the real answer.
  await app.evaluate(({ipcMain}) => {
    const handlers = (ipcMain as any)._invokeHandlers, invoke = handlers.get('hq:call')
    handlers.set('hq:call', async (event: any, op: string, q: any) => {
      const result = await invoke(event,op,q)
      if (op === 'send') {
        ;(globalThis as any).heldStatus = result.status
        await new Promise(resolve => { (globalThis as any).releaseSend = resolve })
      }
      return result
    })
  })
  await page.evaluate(() => {
    const events = (window as any).lostProfile = [] as string[]
    window.hq.listen(e => {
      if (e.kind === 'connection' && e.profile === 'jasper') events.push(e.state)
    })
  })
  const draft = page.locator('#composer'), words = 'Check the amber sketch'
  await draft.fill(words)
  await draft.press('Enter')
  await expect.poll(() => app.evaluate(() => (globalThis as any).heldStatus)).toBe('started')
  server.sockets.get('jasper')!.terminate()
  await expect.poll(() => page.evaluate(() => (window as any).lostProfile)).toContain('reconnecting')
  if (back) await expect.poll(() => page.evaluate(() => (window as any).lostProfile.slice((window as any).lostProfile.indexOf('reconnecting')).at(-1)),{timeout:30000}).toBe('online')
  await app.evaluate(() => (globalThis as any).releaseSend())
  await expect(page.locator('.delivery')).toHaveCount(0)
  await expect(page.getByText('Connection changed before confirmation.', {exact:true})).toHaveCount(0)
  await page.reload()
  await expect(page.locator('.user .bubble').filter({hasText:words})).toHaveCount(1)
  await expect(draft).toHaveValue('')
  await expect(page.locator('.delivery')).toHaveCount(0)
  expect(await page.evaluate(()=>window.hq.call('recoveryList',undefined))).toEqual([])
  expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(1)
})

test('an interrupted turn that reached the chat is settled without a second submit', async ({hq:{page,server}})=>{
  await jasper(page)
  const draft=page.locator('#composer')
  server.interruptSubmit='after'
  await draft.fill('Check the seats')
  await draft.press('Enter')
  await expect(page.locator('.assistant .bubble').last()).toContainText('I received the notes.')
  await expect(page.locator('.delivery')).toHaveCount(0)
  await page.reload()
  await expect(page.locator('.assistant .bubble').last()).toContainText('I received the notes.')
  await expect(page.locator('.user .bubble').filter({hasText:'Check the seats'})).toHaveCount(1)
  await expect(draft).toHaveValue('')
  expect(await page.evaluate(()=>window.hq.call('recoveryList',undefined))).toEqual([])
  expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(1)
})

test('losing both the submit socket and a verification socket never duplicates a stored input', async ({ hq: { page, server } }) => {
  await jasper(page)
  const answer = server.answer.bind(server)
  const sid = 'jasper-main'
  const stored = server.threads.get(sid)!
  let input: string | undefined
  let lostCheck = false
  server.answer = (profile, method, params) => {
    if (method === 'prompt.submit' && !input) {
      input = params.input_id
      stored.push({ role: 'user', row_id: stored.length + 1, input_id: input, text: params.text, timestamp: Date.now() / 1000 })
      server.sockets.get(profile)!.terminate()
      return new Promise(() => {})
    }
    if (input && !lostCheck && method === 'session.transcript' && params.session_id === sid && params.limit === 120) {
      lostCheck = true
      server.sockets.get(profile)!.terminate()
      return new Promise(() => {})
    }
    return answer(profile, method, params)
  }
  await page.locator('#composer').fill('Review the green sketch')
  await page.locator('#composer').press('Enter')
  await expect.poll(() => lostCheck, { timeout: 20000 }).toBe(true)
  await expect.poll(() => page.evaluate(() => window.hq.call('recoveryList', undefined)), { timeout: 25000 }).toEqual([])
  await expect(page.locator('.delivery')).toHaveCount(0)
  expect(server.calls.filter(c => c.method === 'prompt.submit')).toHaveLength(1)
  expect(stored.filter(r => r.role === 'user' && r.input_id === input)).toHaveLength(1)
})

test('a matching message without the input ID is not delivery proof', async ({hq:{page,server}},info)=>{
  await jasper(page)
  server.interruptSubmit = 'unidentified'
  const draft = page.locator('#composer')
  await draft.fill('Check the seats')
  await draft.press('Enter')
  await expect(page.locator('.assistant .bubble').last()).toContainText('I received the notes.')
  const delivery = page.locator('.delivery')
  await expect(delivery).toContainText('Confirming delivery…')
  await expect(delivery.getByRole('button')).toHaveCount(0)
  for (const theme of ['light','dark']) {
    await page.evaluate(t=>{document.documentElement.dataset.theme=t},theme)
    await delivery.screenshot({path: info.outputPath(`confirming-${theme}.png`), scale:'css'})
  }
  await expect(delivery).toHaveCount(0,{timeout:15000})
  const submits = server.calls.filter(c=>c.method==='prompt.submit')
  expect(submits).toHaveLength(2)
  expect(submits[1].params).toEqual(submits[0].params)
  expect(server.authority.executions).toBe(1)
  expect(server.threads.get('jasper-main')!.filter(r=>r.role==='user' && r.text==='Check the seats')).toHaveLength(1)
  expect(await page.evaluate(()=>window.hq.call('recoveryList',undefined))).toEqual([])
})

test('an identical previous turn cannot swallow an interrupted one after restart',async ({hq:{page,server}})=>{
  const sid='jasper-main', rows=server.threads.get(sid)!
  rows.push({row_id:rows.length+1,role:'user',text:'Yes',timestamp:Date.now()/1000})
  await page.getByTitle('Jasper',{exact:true}).click()
  await expect(page.locator('.user .bubble').last()).toHaveText('Yes')
  const draft=page.locator('#composer')
  server.interruptSubmit='before'
  await draft.fill('Yes')
  await draft.press('Enter')
  await expect(page.locator('.delivery')).toContainText('Confirming delivery…')
  await page.reload()
  await expect(page.locator('.delivery')).toHaveCount(1)
  await expect(draft).toHaveValue('')
  await expect(page.locator('.delivery')).not.toContainText('Send again')
  await expect(page.locator('.delivery')).toContainText('Confirming delivery…')
  expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(1)
  const original=server.calls.find(c=>c.method==='prompt.submit')!
  rows.push({row_id:rows.length+1,role:'user',text:'Yes',input_id:original.params.input_id,timestamp:Date.now()/1000})
  await expect(page.locator('.delivery')).toHaveCount(0,{timeout:15000})
  expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(1)
  await expect.poll(async()=>page.evaluate(()=>window.hq.call('recoveryList',undefined))).toEqual([])
})

test('an uncertain send with a changed attachment stays read-only and never becomes a second editable copy',async ({hq:{page,server,dir}})=>{
  test.setTimeout(155000)
  await jasper(page)
  const draft=page.locator('#composer')
  await draft.fill('Check both files')
  await draft.evaluate(el=>{
    const data=new DataTransfer()
    for(const name of ['one.txt','two.txt']) data.items.add(new File([name],name,{type:'text/plain'}))
    el.dispatchEvent(new ClipboardEvent('paste',{clipboardData:data,bubbles:true,cancelable:true}))
  })
  await expect(page.locator('.attachment-tray .file-chip')).toHaveCount(2)
  server.interruptSubmit='before'
  await draft.press('Enter')
  await expect(page.locator('.delivery')).toContainText('Confirming delivery…')
  const folder=join(dir,'Attachments')
  for(const part of await readdir(folder)){
    const path=join(folder,part,'two.txt')
    if(await readFile(path).catch(()=>null))await writeFile(path,'Changed since sending')
  }
  await page.reload()
  await expect(page.locator('.delivery')).toContainText('Confirming delivery…')
  await expect(page.locator('.delivery').getByRole('button', { name: 'Edit', exact: true })).toHaveCount(0)
  const list=await page.evaluate(()=>window.hq.call('recoveryList',undefined))
  expect(JSON.stringify(list)).not.toContain(dir)
  expect(list[0].files).toEqual(['one.txt','two.txt'])
  await expect(page.locator('.delivery')).toContainText('We couldn’t tell whether your message arrived.', { timeout: 130000 })
  await expect(page.locator('.delivery').getByRole('button')).toHaveText('Dismiss')
  await page.locator('.delivery').getByRole('button', { name: 'Dismiss', exact: true }).click()
  await expect(draft).toHaveValue('')
  expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(1)
})

test('reopening checks past a long reply before offering to resend', async ({ hq: { page, server } }) => {
  await jasper(page)
  const draft = page.locator('#composer')
  server.interruptSubmit = 'before'
  await draft.fill('Review the build logs')
  await draft.press('Enter')
  await expect(page.locator('.delivery')).toContainText('Confirming delivery…')
  const rows = server.threads.get('jasper-main')!
  const send = server.calls.find(c => c.method === 'prompt.submit')!
  rows.push({ row_id: rows.length + 1, role: 'user', text: send.params.text, input_id: send.params.input_id, timestamp: Date.now() / 1000 })
  for (let i = 0; i < 100; i++)
    rows.push({ row_id: rows.length + 1, role: 'assistant', text: 'Checked file ' + i, timestamp: Date.now() / 1000 })
  await page.reload()
  await expect(page.locator('.assistant .bubble').last()).toContainText('Checked file 99')
  await expect(page.locator('.delivery')).toHaveCount(0)
  expect(await page.evaluate(() => window.hq.call('recoveryList', undefined))).toEqual([])
  expect(server.calls.filter(c => c.method === 'prompt.submit')).toHaveLength(1)
})

for (const action of ['retry', 'Cancel', 'Edit', 'restart', 'timeout', 'limit']) test(`lost upload: ${action} before submit`,async ({hq:{page,server}},info)=>{
  await jasper(page)
  const draft = page.locator('#composer')
  await draft.fill('Check the sketch')
  await draft.evaluate(el=>{
    const data=new DataTransfer()
    data.items.add(new File([Uint8Array.from(atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='), c=>c.charCodeAt(0))],'sketch.png',{type:'image/png'}))
    el.dispatchEvent(new ClipboardEvent('paste',{clipboardData:data,bubbles:true,cancelable:true}))
  })
  await expect(page.locator('.attachment-tray .file-chip')).toHaveCount(1)
  test.setTimeout(150000)
  const answer = server.answer.bind(server)
  let lost = false
  server.answer = (profile, method, params) => {
    if (method === 'image.attach_bytes' && (!lost || action === 'limit')) {
      lost = true
      if (action !== 'timeout') server.sockets.get(profile)!.terminate()
      return new Promise(() => {})
    }
    return answer(profile, method, params)
  }
  await draft.press('Enter')
  const status = page.locator('.delivery').filter({ hasText: 'Waiting for connection' })
  await expect(status).toBeVisible({timeout:30000})
  const submits = () => server.calls.filter(c=>c.method==='prompt.submit')
  expect(submits()).toHaveLength(0)
  if (action === 'timeout') {
    await expect.poll(()=>submits().map(s=>s.params.text),{timeout:15000}).toEqual(['Check the sketch'])
    await expect(page.locator('.delivery')).toHaveCount(0)
    expect(server.calls.filter(c=>c.method==='image.attach_bytes')).toHaveLength(2)
    expect(server.threads.get('jasper-main')!.filter(row=>row.role==='user' && row.text==='Check the sketch')).toHaveLength(1)
    return
  }
  if (action === 'limit') {
    const failed = page.locator('.delivery')
    await expect(failed).toContainText('Not sent',{timeout:125000})
    await expect(failed.getByRole('button')).toHaveCount(2)
    expect(submits()).toHaveLength(0)
    expect(server.calls.filter(c=>c.method==='image.attach_bytes')).toHaveLength(5)
    for (const theme of ['light','dark']) {
      await page.evaluate(t=>{document.documentElement.dataset.theme=t},theme)
      await failed.screenshot({path: info.outputPath(`not-sent-${theme}.png`), scale:'css'})
    }
    server.answer = answer
    await failed.getByRole('button',{name:'Send again'}).click()
    await expect(failed).toHaveCount(0)
    expect(submits()).toHaveLength(1)
    return
  }
  if (action === 'restart') {
    await page.reload()
    await expect.poll(()=>submits().map(s=>s.params.text),{timeout:25000}).toEqual(['Check the sketch'])
    await expect(page.locator('.delivery')).toHaveCount(0)
    expect(server.calls.filter(c=>c.method==='image.attach_bytes')).toHaveLength(2)
    return
  }
  if (action !== 'retry') {
    await status.getByRole('button', { name: action }).click()
    await expect(status).toHaveCount(0)
    await expect(draft).toHaveValue(action === 'Edit' ? 'Check the sketch' : '')
    await expect.poll(async()=>page.evaluate(()=>window.hq.call('recoveryList',undefined))).toEqual([])
    expect(submits()).toHaveLength(0)
    return
  }
  for (const theme of ['light','dark']) {
    await page.evaluate(t=>{document.documentElement.dataset.theme=t},theme)
    await status.screenshot({path: info.outputPath(`waiting-${theme}.png`), scale:'css'})
  }
  await draft.fill('Then check the plan')
  await draft.press('Enter')
  await expect.poll(()=>submits().map(s=>s.params.text),{timeout:25000}).toEqual(['Check the sketch','Then check the plan'])
  expect(server.calls.filter(c=>c.method==='image.attach_bytes')).toHaveLength(2)
})

test('a bare conflict never exposes an editable resend',async ({hq:{page,server}},info)=>{
  test.setTimeout(150000)
  await jasper(page)
  server.interruptSubmit='unidentified'
  server.authority.bare=true
  await page.locator('#composer').fill('Review the schedule')
  await page.locator('#composer').press('Enter')
  const status = page.locator('.delivery')
  await expect(status).toContainText('Confirming delivery…')
  await expect(status).toContainText('We couldn’t tell whether your message arrived.',{timeout:130000})
  await expect(status.getByRole('button')).toHaveCount(1)
  const attempts = server.calls.filter(c=>c.method==='prompt.submit')
  expect(attempts).toHaveLength(6)
  for (const replay of attempts) expect(replay.params).toEqual(attempts[0].params)
  expect(server.authority.executions).toBe(1)
  for (const theme of ['light','dark']) {
    await page.evaluate(t=>{document.documentElement.dataset.theme=t},theme)
    await status.screenshot({path: info.outputPath(`unresolved-${theme}.png`), scale:'css'})
  }
  // Uncertainty is not a permanent hold on a later, distinct message.
  server.interruptSubmit = undefined
  await page.locator('#composer').fill('Continue with the blue sketch')
  await page.locator('#composer').press('Enter')
  await expect.poll(() => server.calls.filter(c => c.method === 'prompt.submit').length, { timeout: 15000 }).toBe(7)
  const submits = server.calls.filter(c => c.method === 'prompt.submit')
  expect(submits[0].params.input_id).not.toBe(submits[6].params.input_id)
  await status.getByRole('button',{name:'Dismiss'}).click()
  await expect(status).toHaveCount(0)
})

for (const joined of [false,true]) test(`parked send with a lost receipt matches only its stored submission, joined=${joined}`, async ({hq})=>{
  const {page,server}=hq
  const {frame}=await import('./support/mixed-queue')
  const sid='jasper-main', text='Check the amber dots.', id='parked-amber'
  await jasper(page)
  const answer=server.answer.bind(server)
  server.answer=(profile,method,p)=>{
    if(method!=='prompt.submit')return answer(profile,method,p)
    server.interruptSubmit='unidentified'
    try {return answer(profile,method,p)} finally {
      const stored=server.threads.get(sid)!.at(-2)!
      const caption=text+'\n\n[Sent from HQ on iPhone]'
      const body=joined ? frame([caption])+'\n\n[Image attached at: /srv/demo/one.png]' : caption
      Object.assign(stored,{text:body,content:body,display_metadata:joined ?
        {submission_id:p.input_id,submission_ids:[p.input_id],typed_ask:body} : {submission_id:p.input_id}})
    }
  }
  await page.evaluate(({sid,id,text})=>window.hq.call('outbox',{
    action:'add',profile:'jasper',key:'jasper::',session:sid,id,text,files:[],
  }),{sid,id,text})
  await page.reload()
  for(const restart of [false,true]) {
    if(restart) await page.reload()
    await expect(page.locator('.assistant .bubble').last()).toContainText('I received the notes.',{timeout:20000})
    const user=page.locator('.chat .message.user').filter({hasText:text})
    await expect(user).toHaveCount(1)
    await expect(user.locator('.user-content')).toHaveText(text)
    await expect(page.locator('.delivery')).toHaveCount(0)
    expect(await page.evaluate(()=>window.hq.call('recoveryList',undefined))).toEqual([])
    expect(await page.evaluate(()=>window.hq.call('outbox',{action:'list'}))).toEqual([])
    expect(server.calls.filter(c=>c.method==='prompt.submit').map(c=>c.params.input_id)).toEqual([id])
    expect(server.authority.executions).toBe(1)
  }
})
