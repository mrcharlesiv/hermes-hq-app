import {test, expect, Fixture} from './support/fixture'
import {base, installStudio} from './support/studio'

for (const stage of ['after','upload','edit','unidentified','refused','socket','receipt','waiting-unknown'] as const)
  test(`linked Hermes delivery: ${stage}`, async ({hq:{app,page,server}},info) => {
    test.setTimeout(155000)
    const studio=new Fixture()
    try {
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
      const chat=page.getByRole('dialog',{name:'Jasper · Main chat'}), box=chat.getByRole('textbox')
      const words='Inspect the paper sample.'
      await box.fill(words)
      const submits=()=>studio.calls.filter(c=>c.method==='prompt.submit')
      const status=chat.locator('[data-peer-delivery]')
      const capture=async (label:string)=>{
        for(const theme of ['light','dark']) {
          await page.evaluate(t=>{document.documentElement.dataset.theme=t},theme)
          await status.screenshot({path: info.outputPath(`${label}-${theme}.png`), scale:'css',timeout:2000})
        }
      }
      let uploads=0, lostCheck=false
      studio.authority.bare = stage === 'waiting-unknown'
      if(stage==='after'||stage==='unidentified'||stage==='waiting-unknown') studio.interruptSubmit=stage==='waiting-unknown'?'unidentified':stage
      else if(stage==='socket'||stage==='receipt') {
        const answer=studio.answer.bind(studio), sid='jasper-main', stored=studio.threads.get(sid)!
        const admission_id='peer-admission'
        let input:string|undefined
        studio.answer=(profile,method,p)=>{
          if(method==='prompt.submit'&&!input) {
            input=p.input_id
            stored.push({role:'user',text:p.text,input_id:input,row_id:stored.length+1,timestamp:Date.now()/1000})
            if(stage==='receipt') {
              studio.queueReceipts.set(admission_id,{admission_id,input_id:input,status:'started',text:p.text,ref:{session_id:sid,profile_id:profile}})
              throw Object.assign(Error('No result'),{code:-32603})
            }
            studio.sockets.get(profile)!.terminate()
            return new Promise(()=>{})
          }
          if(method==='prompt.receipt'&&p.admission_id===admission_id) return studio.queueReceipts.get(admission_id)
          if(stage==='socket'&&input&&!lostCheck&&method==='session.transcript'&&p.session_id===sid&&p.limit===120) {
            lostCheck=true
            studio.sockets.get(profile)!.terminate()
            return new Promise(()=>{})
          }
          return answer(profile,method,p)
        }
      }
      else if(stage==='refused') studio.failNext=true
      else {
        await box.evaluate(el=>{
          const data=new DataTransfer()
          data.items.add(new File([Uint8Array.from(atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='), c=>c.charCodeAt(0))],'sketch.png',{type:'image/png'}))
          el.dispatchEvent(new ClipboardEvent('paste',{clipboardData:data,bubbles:true,cancelable:true}))
        })
        await expect(chat.locator('.attachment-tray')).toContainText('sketch.png')
        const answer=studio.answer.bind(studio)
        studio.answer=(profile,method,params)=>{
          if(method==='image.attach_bytes' && ++uploads===1) {
            if(stage==='upload') studio.sockets.get(profile)!.terminate()
            return new Promise(()=>{})
          }
          return answer(profile,method,params)
        }
      }
      const resumeBefore = studio.calls.filter(c=>c.method==='session.resume' && c.profile==='jasper').length
      await chat.getByRole('button',{name:'Send message',exact:true}).click()
      await expect(box).toHaveValue('')
      await expect(status).toContainText(words)
      if(stage==='upload'||stage==='edit') {
        await expect(status).toContainText('Waiting for connection',{timeout:35000})
        expect(submits()).toHaveLength(0)
        await capture('waiting')
        if(stage==='edit') {
          await status.getByRole('button',{name:'Edit'}).click()
          await expect(box).toHaveValue(words)
          await expect(chat.locator('.attachment-tray')).toContainText('sketch.png')
          await expect(status).toHaveCount(0)
          expect(submits()).toHaveLength(0)
          return
        }
      } else if(stage==='waiting-unknown') {
        await expect(status).toContainText('Confirming delivery…',{timeout:20000})
        await expect(status.getByRole('button',{name:'Edit',exact:true})).toHaveCount(0)
        await capture('confirming')
        studio.interruptSubmit=undefined
        for(const text of ['Second paper note','Third paper note']) {
          await box.fill(text)
          await chat.getByRole('button',{name:'Send message',exact:true}).click()
          await expect(box).toHaveValue('')
        }
        await expect(status).toContainText('Third paper note')
        await expect.poll(()=>submits().map(c=>c.params.text),{timeout:130000}).toEqual([...Array(6).fill(words),'Second paper note','Third paper note'])
        for (const replay of submits().slice(1,6)) expect(replay.params).toEqual(submits()[0].params)
        expect(studio.authority.executions).toBe(3)
        await expect(status).toContainText('couldn’t tell')
        await expect(status.getByRole('button')).toHaveText('Dismiss')
        expect(new Set(submits().map(c=>c.params.input_id)).size).toBe(3)
        await expect(chat.locator('.message.user').filter({hasText:words})).toHaveCount(1)
        await capture('waiting-released')
        const stored = studio.threads.get('jasper-main')!
        stored.find(row => row.role === 'user' && row.text === words)!.input_id = submits()[0].params.input_id
        const reads = studio.calls.filter(c=>c.method==='session.resume').length
        await page.keyboard.press('Escape')
        await link.click()
        await expect.poll(()=>studio.calls.filter(c=>c.method==='session.resume').length).toBeGreaterThan(reads)
        await expect(chat.locator('.message.user').filter({hasText:words})).toHaveCount(1)
        expect(submits()).toHaveLength(8)
        return
      } else if(stage==='unidentified') {
        await expect(status).toHaveCount(0,{timeout:15000})
        expect(submits()).toHaveLength(2)
        expect(submits()[1].params).toEqual(submits()[0].params)
        expect(studio.authority.executions).toBe(1)
        const resumes = studio.calls.filter(c=>c.method==='session.resume' && c.profile==='jasper').length - resumeBefore
        expect(resumes).toBeLessThanOrEqual(2)
      } else if(stage==='refused') {
        await expect(status).toContainText('Not sent')
        await capture('refused')
        await status.getByRole('button',{name:'Cancel'}).click()
        await expect(status).toHaveCount(0)
        expect(submits()).toHaveLength(1)
        return
      } else if(stage==='after') {
        await page.keyboard.press('Escape')
        await expect(page.locator('#composer')).toHaveValue('Keep the host draft.')
        await link.click()
      }
      await expect(status).toHaveCount(0,{timeout:30000})
      await expect(box).toHaveValue('')
      await expect(chat.locator('.message.user').filter({hasText:words})).toHaveCount(1)
      expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
      expect(submits()).toHaveLength(stage==='unidentified'?2:1)
      expect(studio.threads.get('jasper-main')!.filter(row=>row.role==='user' && row.text===words)).toHaveLength(1)
      if(stage==='upload') expect(uploads).toBe(2)
      if(stage==='socket') expect(lostCheck).toBe(true)
      if(stage==='receipt') expect(studio.calls.filter(c=>c.method==='prompt.receipt')).toHaveLength(1)
    } finally {for(const socket of studio.gateway.clients)socket.terminate();studio.gateway.close()}
  })
