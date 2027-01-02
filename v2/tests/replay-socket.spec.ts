import { expect, jasper, test, Fixture } from './support/fixture'
import { base, installStudio } from './support/studio'
import { conflict } from './support/authority'

test.use({withAgent:true})
for (const peer of [false,true]) for (const stage of ['before','after','typed','photo','restart','fifo'] as const)
  test(`${peer?'linked':'own'} exact authority: socket loss ${stage}`, async ({hq})=>{
    const {app,page,server} = hq
    test.setTimeout(80000)
    const source = peer ? new Fixture() : server
    const sid = 'jasper-main', text = 'Inspect the edge of the paper.'
    try {
      if (peer) {
        await installStudio(app,source)
        await app.evaluate(()=>Object.assign(globalThis,{studioAttempts:1}) && undefined)
      }
      await jasper(page)
      if (peer) {
        await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio'}),base)
        await expect.poll(()=>app.windows().length).toBe(2)
        // Relaunch the account that owns the pending linked conversation.
        const studio = app.windows().find(w=>w!==page)!
        await studio.locator('#composer').waitFor()
        await studio.evaluate(()=>window.hq.call('gatewayUse',{id:''}))
        await page.getByRole('button',{name:'Create chat or group',exact:true}).click()
        await page.getByRole('menuitem',{name:'Add Bots from gateways',exact:true}).click()
        const picker=page.getByRole('dialog',{name:'Add Bots from gateways'})
        await picker.getByRole('switch',{name:'Jasper · @jasper · Studio',exact:true}).click()
        await picker.getByRole('button',{name:'Done',exact:true}).click()
        await page.getByTitle('Jasper · @jasper · Studio',{exact:true}).click()
      }
      const chat = page.getByRole('dialog',{name:'Jasper · Main chat'})
      const box = peer ? chat.getByRole('textbox') : page.locator('#composer')
      const status = peer ? chat.locator('[data-peer-delivery]') : page.locator('.delivery')
      const answer = source.answer.bind(source)
      let first = true
      source.answer = (profile,method,p)=>{
        if (method !== 'prompt.submit') return answer(profile,method,p)
        if (!first) {
          if (stage === 'typed') throw conflict(true)
          return answer(profile,method,p)
        }
        first = false
        if (stage !== 'before') {
          source.interruptSubmit = 'unidentified'
          try { answer(profile,method,p) } catch (e) {
            if ((e as {code?:number}).code !== -32603) throw e
          }
        }
        if (stage==='restart' || stage==='fifo') throw Object.assign(Error('No result'),{code:-32603})
        source.sockets.get(profile)!.terminate()
        return new Promise(()=>{})
      }
      await box.fill(text)
      if (stage === 'photo') {
        await box.evaluate(el=>{
          const data=new DataTransfer()
          data.items.add(new File([Uint8Array.from(atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='),c=>c.charCodeAt(0))],'sketch.png',{type:'image/png'}))
          el.dispatchEvent(new ClipboardEvent('paste',{clipboardData:data,bubbles:true,cancelable:true}))
        })
        await expect((peer ? chat : page).locator('.attachment-tray:visible')).toContainText('sketch.png')
      }
      if (peer) await chat.getByRole('button',{name:'Send message',exact:true}).click()
      else await box.press('Enter')
      const sends = () => source.calls.filter(c=>c.method==='prompt.submit')
      if (stage==='fifo') {
        await expect(status).toContainText('Confirming delivery…')
        for (const later of ['Another sample','Another sample']) {
          await box.fill(later)
          if (peer) await chat.getByRole('button',{name:'Send message',exact:true}).click()
          else await box.press('Enter')
          await expect(box).toHaveValue('')
        }
        expect(sends()).toHaveLength(1)
        await expect.poll(()=>sends().map(c=>c.params.text),{timeout:25000}).toEqual([text,text,'Another sample','Another sample'])
        expect(sends()[0].params).toEqual(sends()[1].params)
        expect(new Set(sends().map(c=>c.params.input_id)).size).toBe(3)
        expect(source.authority.executions).toBe(3)
        expect(source.authority.stored.size).toBe(3)
        expect(source.threads.get(sid)!.filter(r=>r.role==='user' && r.text==='Another sample')).toHaveLength(2)
        return
      }
      if (stage==='restart') {
        await expect(status).toContainText('Confirming delivery…')
        expect(sends()).toHaveLength(1)
        const next = await hq.relaunch()
        if (peer) await installStudio(next.app,source,false,base,true)
        await expect.poll(()=>sends().length,{timeout:50000}).toBe(2)
        if (peer) await next.page.getByTitle('Jasper · @jasper · Studio',{exact:true}).click()
        await expect(next.page.locator(peer?'[data-peer-delivery]':'.delivery')).toHaveCount(0)
      } else {
        await expect.poll(()=>sends().length,{timeout:50000}).toBe(2)
        await expect(status).toHaveCount(0,{timeout:15000})
      }
      expect(sends()).toHaveLength(2)
      expect(sends()[0].params).toEqual(sends()[1].params)
      expect(sends()[0].params.session_id).toBe(sid)
      expect(sends()[0].params.input_id).toBeTruthy()
      if (stage==='photo') expect(sends()[1].params.attachments).toEqual([{path:'/tmp/example.png',mime:'image/png'}])
      expect(source.authority.executions).toBe(1)
      expect(source.authority.stored.size).toBe(1)
      expect(source.threads.get(sid)!.filter(r=>r.role==='user' && r.text===text)).toHaveLength(1)
      if (peer) expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
    } finally {
      if (peer) {for (const socket of source.gateway.clients) socket.terminate(); source.gateway.close()}
    }
  })
