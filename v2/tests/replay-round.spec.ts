import { expect, jasper, test } from './support/fixture'

test.use({ withAgent: true })
for (const stage of ['before','unidentified'] as const) test(`exact replay after process restart: ${stage}`, async ({hq}) => {
  await jasper(hq.page)
  const server = hq.server, text = 'Check the paper sample again'
  server.interruptSubmit = stage
  const draft = hq.page.locator('#composer')
  await draft.fill(text); await draft.press('Enter')
  await expect(hq.page.locator('.delivery')).toContainText('Confirming delivery…')
  const next = await hq.relaunch()
  const sends = () => server.calls.filter(c => c.method === 'prompt.submit')
  await expect.poll(()=>sends().length,{timeout:25000}).toBe(2)
  await expect.poll(()=>next.page.evaluate(()=>window.hq.call('recoveryList',undefined))).toEqual([])
  expect(sends()[0].params).toEqual(sends()[1].params)
  expect(server.authority.executions).toBe(1)
  expect(server.threads.get('jasper-main')!.filter(r=>r.role==='user' && r.text===text)).toHaveLength(1)
})

test('a disconnect during the last read leaves the exact write for reconnect',async ({hq:{page,server}})=>{
  await jasper(page)
  const box=page.locator('#composer'),sid='jasper-main'
  server.interruptSubmit='unidentified'
  await box.fill('Inspect the paper sample'); await box.press('Enter')
  await expect(page.locator('.delivery')).toContainText('Confirming delivery…')
  const sends=()=>server.calls.filter(c=>c.method==='prompt.submit')
  const id=String(sends()[0].params.input_id)
  const answer=server.answer.bind(server)
  let dropped=false
  server.answer=(p,m,q)=>{
    if (!dropped && m==='session.transcript' && q.session_id===sid && q.limit===120) {
      dropped=true
      server.sockets.get(p)!.terminate()
      return new Promise(()=>{})
    }
    return answer(p,m,q)
  }
  const result=await page.evaluate(({id,sid})=>window.hq.call('recoveryCheck',{profile:'jasper',id,sid,last:true}),{id,sid})
  expect(dropped).toBe(true)
  expect(result).toBe('offline')
  await expect.poll(()=>sends().length,{timeout:25000}).toBe(2)
  expect(sends()[1].params).toEqual(sends()[0].params)
  expect(server.authority.executions).toBe(1)
})

for (const action of ['withdraw','stop','dismiss']) test(`main revokes the durable claim before ${action} returns`,async ({hq})=>{
  const {page,server}=hq
  await jasper(page)
  const box=page.locator('#composer'), sid='jasper-main'
  server.interruptSubmit='unidentified'
  const writes=()=>server.calls.filter(c=>c.method==='prompt.submit')
  await box.fill('Inspect the paper sample'); await box.press('Enter')
  await expect(page.locator('.delivery')).toContainText('Confirming delivery…')
  const id=String(writes()[0].params.input_id)
  const answer=server.answer.bind(server)
  let release!:()=>void
  const held=new Promise<void>(resolve=>{release=resolve})
  server.answer=(p,m,q)=>m==='prompt.cancel'||m==='session.interrupt' ? held.then(()=>answer(p,m,q)) : answer(p,m,q)
  const request=page.evaluate(async ({action,id,sid})=>{
    const profile='jasper'
    if (action==='dismiss') return window.hq.call('recoveryRemove',{profile,id})
    if (action==='withdraw') return window.hq.call('withdrawSend',{profile,id,sid}).catch(()=>{})
    return window.hq.rpc(profile,'session.interrupt',{session_id:sid,execution_generation:1,hold_queue:true}).catch(()=>{})
  },{action,id,sid})
  try {
    if (action==='dismiss') await request
    else await expect.poll(()=>server.calls.some(c=>c.method===(action==='withdraw'?'prompt.cancel':'session.interrupt'))).toBe(true)
    const rows=await page.evaluate(()=>window.hq.call('recoveryList',undefined))
    expect(rows.map(r=>r.failure?.exhausted)).toEqual(action==='dismiss'?[]:[true])
    await page.evaluate(({id,sid})=>window.hq.call('recoveryCheck',{profile:'jasper',id,sid,last:true}),{id,sid})
    expect(writes()).toHaveLength(1)
    expect(server.authority.executions).toBe(1)
  } finally {release(); await request}
})
