import { expect, Fixture, jasper, test } from './support/fixture'
import { base, installStudio } from './support/studio'

test.use({withAgent:true})

test('one renderer, two admitted sources and one submit each without mounting peer Chat', async ({hq:{app,page,server}}) => {
  const studio = new Fixture()
  try {
    await jasper(page)
    await installStudio(app, studio)
    await app.evaluate(() => { (globalThis as any).studioAttempts = 1 })
    await page.evaluate(address => window.hq.call('gatewayAdd', { address, name: 'Studio', stayInPicker: true }), base)
    const id = (await page.evaluate(() => window.hq.call('gatewayList', undefined))).gateways.find(a => a.name === 'Studio')!.id
    const admitted = await page.evaluate(async id => {
      const port = window.hq, profile = 'jasper'
      await port.call('linkedBots', { refresh:true })
      await port.call('linkedBots', { refresh:true, source:id })
      await port.call('linkedBots', { change:{ id, profile, enabled:true } })
      const token = crypto.randomUUID()
      const host = await port.call('host',undefined)
      const view = await port.call('linkedChat',{action:'open',token,id,profile,reading:{}})
      const log = (window as any).chatProof = { saved:false, stream:false, foreign:false }
      port.listen(event => {
        if (event.kind === 'sendSaved') log.saved = !!host.chatChannel && (event as any).chatStamp?.channel === host.chatChannel
        if (event.kind === 'linkedChat' && event.token === token) {
          if (event.view.stream === view?.stream && !!view?.stream) log.stream = true
          if (JSON.stringify(event.view.rows).includes('Amber wheel')) log.foreign = true
        }
      })
      ;(window as any).peer = {token, owner:view?.owner, scope:view?.scope}
      return { independent:!!view?.stream && !!host.chatChannel && view.stream !== host.chatChannel, writable:view?.writable }
    },id)
    expect(admitted).toEqual({independent:true,writable:true})
    const draft = page.locator('#composer')
    await draft.fill('Amber wheel')
    await Promise.all([draft.press('Enter'),page.evaluate(() => window.hq.call('linkedChat',{
      ...(window as any).peer, action:'send', text:'Quartz dial',
    }).then(()=>undefined))])
    await expect.poll(() => page.evaluate(()=>(window as any).chatProof)).toEqual({saved:true,stream:true,foreign:false})
    await expect(page.locator('#linked-composer')).toHaveCount(0)
    await expect(page.getByText('Quartz dial')).toHaveCount(0)
    await page.evaluate(() => window.hq.call('linkedChat',{action:'close',token:(window as any).peer.token}))
    for (const [fixture,word] of [[studio,'Quartz dial'],[server,'Amber wheel']] as const) {
      const sent = fixture.calls.filter(c=>c.method==='prompt.submit')
      expect(sent).toHaveLength(1)
      expect(JSON.stringify(sent[0].params)).toContain(word)
    }
    expect(app.windows()).toHaveLength(1)
  } finally {
    for (const socket of studio.gateway.clients) socket.terminate()
    studio.gateway.close()
  }
})
