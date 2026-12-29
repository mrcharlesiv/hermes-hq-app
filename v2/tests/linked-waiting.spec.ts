import { expect, jasper, test, Fixture } from './support/fixture'
import { base, installStudio } from './support/studio'

test.use({withAgent:true})
// A linked message that has not left yet is held only by HQ. Quit before its
// dispatch, optionally pass through an older build, and start again.
test('linked waiting messages survive a quit before dispatch and leave once, in order', async ({hq})=>{
    const {app,page,server} = hq
    test.setTimeout(120000)
    const source = new Fixture()
    const sid = 'jasper-main', first = 'Inspect the edge of the paper.', second = 'Then compare the blue sketch.'
    try {
      await installStudio(app,source)
      await app.evaluate(()=>Object.assign(globalThis,{studioAttempts:1}) && undefined)
      await jasper(page)
      await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio'}),base)
      await expect.poll(()=>app.windows().length).toBe(2)
      const studio = app.windows().find(w=>w!==page)!
      await studio.locator('#composer').waitFor()
      await studio.evaluate(()=>window.hq.call('gatewayUse',{id:''}))
      await page.getByRole('button',{name:'Create chat or group',exact:true}).click()
      await page.getByRole('menuitem',{name:'Add Bots from gateways',exact:true}).click()
      const picker=page.getByRole('dialog',{name:'Add Bots from gateways'})
      await picker.getByRole('switch',{name:'Jasper · @jasper · Studio',exact:true}).click()
      await picker.getByRole('button',{name:'Done',exact:true}).click()
      await page.getByTitle('Jasper · @jasper · Studio',{exact:true}).click()
      const chat = page.getByRole('dialog',{name:'Jasper · Main chat'}), box = chat.getByRole('textbox')
      const status = chat.locator('[data-peer-delivery]')
      const answer = source.answer.bind(source)
      let held = true, uploads = 0
      source.answer = (profile,method,p)=>{
        if (method === 'image.attach_bytes') {
          uploads++
          if (held) return new Promise(()=>{})
        }
        return answer(profile,method,p)
      }
      await box.fill(first)
      await box.evaluate(el=>{
        const data=new DataTransfer()
        data.items.add(new File([Uint8Array.from(atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='),c=>c.charCodeAt(0))],'sketch.png',{type:'image/png'}))
        el.dispatchEvent(new ClipboardEvent('paste',{clipboardData:data,bubbles:true,cancelable:true}))
      })
      await expect(chat.locator('.attachment-tray:visible')).toContainText('sketch.png')
      await chat.getByRole('button',{name:'Send message',exact:true}).click()
      await expect(box).toHaveValue('')
      await expect(status).toContainText(first)
      await box.fill(second)
      await chat.getByRole('button',{name:'Send message',exact:true}).click()
      await expect(box).toHaveValue('')
      await expect(status).toContainText(second)
      await expect.poll(()=>uploads).toBeGreaterThan(0)
      const sends = () => source.calls.filter(c=>c.method==='prompt.submit')
      expect(sends()).toHaveLength(0)
      const reopen = async (session: typeof hq) => {
        await installStudio(session.app,source,false,base,true)
        await session.page.getByTitle('Jasper · @jasper · Studio',{exact:true}).click()
        const dialog = session.page.getByRole('dialog',{name:'Jasper · Main chat'})
        await expect(dialog.getByRole('textbox')).toBeEditable()
        return dialog
      }
      held = false
      const next = await hq.relaunch()
      await installStudio(next.app,source,false,base,true)
      await expect(next.page.getByTitle('Jasper · @jasper · Studio',{exact:true})).toBeVisible()
      await expect.poll(()=>sends().map(c=>c.params.text),{timeout:60000}).toEqual([first,second])
      await expect(next.page.getByRole('dialog',{name:'Jasper · Main chat'})).toHaveCount(0)
      await next.page.getByTitle('Jasper · @jasper · Studio',{exact:true}).click()
      const dialog = next.page.getByRole('dialog',{name:'Jasper · Main chat'})
      await expect(dialog.getByRole('textbox')).toBeEditable()
      await expect(dialog.locator('[data-peer-delivery]')).toHaveCount(0,{timeout:15000})
      expect(sends()[0].params.attachments).toEqual([{path:'/tmp/example.png',mime:'image/png'}])
      expect(sends()[1].params.attachments ?? []).toEqual([])
      expect(sends().map(c=>c.params.session_id)).toEqual([sid,sid])
      expect(source.authority.executions).toBe(2)
      for (const text of [first,second])
        expect(source.threads.get(sid)!.filter(r=>r.role==='user' && String(r.text).includes(text))).toHaveLength(1)
      expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
      // Exactly once: another start finds nothing left to send.
      const again = await next.relaunch()
      const last = await reopen(again)
      await expect(last.locator('[data-peer-delivery]')).toHaveCount(0)
      await again.page.waitForTimeout(3000)
      expect(sends()).toHaveLength(2)
    } finally {
      for (const socket of source.gateway.clients) socket.terminate(); source.gateway.close()
    }
  })
