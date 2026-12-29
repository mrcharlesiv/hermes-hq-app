import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { expect, Fixture, jasper, test, type Session } from './support/fixture'
import { base, installStudio } from './support/studio'
import { gateway as clawGateway, sid as clawSession } from './support/open-claw'

async function select(content: Locator, text: string) {
  await content.scrollIntoViewIfNeeded()
  await content.evaluate((node, text) => {
    node.closest<HTMLElement>('.bubble')!.focus({preventScroll:true})
    const walk=document.createTreeWalker(node,NodeFilter.SHOW_TEXT)
    let target:Node|null
    while((target=walk.nextNode())) {
      const at=target.textContent!.indexOf(text)
      if(at<0)continue
      const range=document.createRange();range.setStart(target,at);range.setEnd(target,at+text.length)
      // A folded quote changes transcript height. Scroll the actual excerpt,
      // not the whole multi-paragraph Markdown container behind its sticky header.
      const log=node.closest<HTMLElement>('[role=log]'),root=node.closest('.chat')
      if(log&&root){
        const rect=range.getBoundingClientRect(),box=log.getBoundingClientRect()
        const top=Math.max(box.top,root.querySelector('header')?.getBoundingClientRect().bottom??box.top)+12
        const bottom=Math.min(box.bottom,root.querySelector('.composer-dock')?.getBoundingClientRect().top??box.bottom)-12
        if(rect.top<top)log.scrollTop-=top-rect.top
        else if(rect.bottom>bottom)log.scrollTop+=rect.bottom-bottom
      }
      const selection=getSelection()!;selection.removeAllRanges();selection.addRange(range)
      document.dispatchEvent(new Event('selectionchange'));return
    }
    throw Error('Missing fictional excerpt')
  },text)
}
const bar=(page:Page)=>page.locator('.selection-quote-bar')
test.beforeEach(async({hq:{page}})=>{await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'})})
async function embedded(hq:Session, run:(value:{studio:Fixture;remote:Page;draft:Locator;content:Locator;chat:Locator})=>Promise<void>) {
  const {app,page}=hq, studio=new Fixture()
  try {
    await jasper(page);await hq.resize(1440,900)
    await installStudio(app,studio)
    await app.evaluate(()=>{Reflect.set(globalThis,'studioAttempts',1)})
    await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio'}),base)
    await expect.poll(()=>app.windows().length).toBe(2)
    const remote=app.windows().find(w=>w!==page)!
    await jasper(remote)
    await page.locator('#composer').fill('Home draft untouched')
    await page.evaluate(()=>window.hq.call('gatewayTabs',{enabled:true}))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio',{name:'All Gateways',exact:true}).click()
    await page.locator('#bot-list').getByRole('region',{name:'Studio',exact:true}).getByRole('button',{name:'Jasper · Studio',exact:true}).click()
    const draft=page.locator('#linked-composer'), chat=page.locator('.all-gateway-chat')
    await expect(draft).toBeEnabled()
    const content=chat.locator('.assistant .markdown').filter({hasText:'Bring both samples'}).first()
    await run({studio,remote,draft,content,chat})
  } finally {for(const socket of studio.gateway.clients)socket.terminate();studio.gateway.close()}
}

test('embedded quotes retain undo and owner drafts, send separately, and render interleaved after reload',async({hq},info)=>{
  const {app,page,server,resize}=hq
  const studio=new Fixture()
  try {
    await jasper(page);await resize(1440,900)
    await installStudio(app,studio)
    await app.evaluate(()=>{Reflect.set(globalThis,'studioAttempts',1)})
    await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio'}),base)
    await expect.poll(()=>app.windows().length).toBe(2)
    const remote=app.windows().find(w=>w!==page)!
    await jasper(remote)
    await page.locator('#composer').fill('Home draft untouched')
    await page.evaluate(()=>window.hq.call('gatewayTabs',{enabled:true}))
    await page.locator('.side-top .page-heading button').click()
    await page.getByRole('menuitemradio',{name:'All Gateways',exact:true}).click()
    const away=page.locator('#bot-list').getByRole('region',{name:'Studio',exact:true})
    const home=page.locator('#bot-list').getByRole('region',{name:'This Mac',exact:true})
    const open=()=>away.getByRole('button',{name:'Jasper · Studio',exact:true}).click()
    await open()
    const draft=page.locator('#linked-composer')
    await expect(draft).toBeEnabled();await draft.fill('Before')
    const content=page.locator('.all-gateway-chat .assistant .markdown').filter({hasText:'Bring both samples'}).first()
    const quiet=await app.evaluate(({BrowserWindow})=>({loaded:process.env.Q_ELECTRON_QUIET_LOADED==='1',windows:BrowserWindow.getAllWindows().map(w=>({opacity:w.getOpacity(),focused:w.isFocused(),focusable:w.isFocusable()}))}))
    await writeFile(info.outputPath('quiet-window.json'),JSON.stringify(quiet,null,2))
    if(quiet.loaded)expect(quiet.windows).toEqual([expect.objectContaining({opacity:0,focused:false,focusable:false}),expect.objectContaining({opacity:0,focused:false,focusable:false})])
    await select(content,'a pencil')
    await page.screenshot({path:info.outputPath('embedded-selection-state-light.png')})
    await expect(bar(page)).toBeVisible()
    await page.screenshot({path:info.outputPath('embedded-light.png')})
    await bar(page).getByRole('button',{name:'Quote',exact:true}).click()
    await expect(draft).toHaveValue('Before\n\n> a pencil\n\n')
    await expect(draft).toBeFocused()
    await draft.press('Meta+z');await expect(draft).toHaveValue('Before')
    await draft.press('Meta+Shift+z');await expect(draft).toHaveValue('Before\n\n> a pencil\n\n')
    await select(content,'white card');await page.keyboard.press('Tab')
    const field=bar(page).getByRole('textbox',{name:'Reply to this'})
    await expect(field).toBeFocused();await field.fill('Separate owner reply')
    await page.emulateMedia({colorScheme:'dark',reducedMotion:'reduce'})
    await page.screenshot({path:info.outputPath('embedded-dark.png')})
    await field.press('Enter');await expect(bar(page)).toHaveCount(0)
    await expect(draft).toBeFocused()
    await expect(draft).toHaveValue('Before\n\n> a pencil\n\n')
    await expect.poll(()=>studio.calls.filter(c=>c.method==='prompt.submit').at(-1)?.params.text).toBe('> white card\n\nSeparate owner reply')
    expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
    await expect(page.locator('.all-gateway-chat .user-content blockquote')).toContainText(['white card'])
    await draft.fill('Before\n\n> a pencil\n\nBetween')
    await select(content,'a pencil');await bar(page).getByRole('textbox').fill('Keep on owner switch')
    await home.getByRole('button',{name:'Jasper · This Mac',exact:true}).click()
    await expect(bar(page)).toHaveCount(0);await expect(page.locator('#composer')).toHaveValue('Home draft untouched')
    await open()
    await expect(draft).toHaveValue('Before\n\n> a pencil\n\nBetween\n\n> a pencil\n\nKeep on owner switch')
    await page.reload();await open()
    await expect(draft).toHaveValue('Before\n\n> a pencil\n\nBetween\n\n> a pencil\n\nKeep on owner switch')
    await expect(page.locator('.all-gateway-chat .user-content blockquote')).toContainText(['white card'])
    await draft.press('Enter')
    const interleaved=page.locator('.all-gateway-chat .user-content').filter({hasText:'Before'})
    // A reloaded unsent draft has no in-memory app insertion spans: it is
    // deliberately literal, with every excerpt and answer byte preserved.
    // Typed quotes are drawn as quotes, never made compact.
    await expect(interleaved.locator('blockquote')).toHaveText(['a pencil', 'a pencil'])
    await expect(interleaved.locator('.compact-quote')).toHaveCount(0)
    await page.reload();await open()
    await expect(page.locator('.all-gateway-chat .user-content').filter({hasText:'Before'}).locator('blockquote')).toHaveText(['a pencil', 'a pencil'])
    expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
  } finally {for(const socket of studio.gateway.clients)socket.terminate();studio.gateway.close()}
})

test('embedded selections spanning messages are rejected and scrolling the source away dismisses like ordinary chat',async({hq})=>{
  await embedded(hq,async({draft,content,chat,studio})=>{
    const {page,server}=hq
    await draft.fill('Owner draft remains')
    await select(content,'a pencil');await expect(bar(page)).toBeVisible()
    await chat.evaluate(root=>{
      const messages=root.querySelectorAll('.assistant .markdown')
      const first=messages[messages.length-2], last=messages[messages.length-1]
      first.closest<HTMLElement>('.bubble')!.focus({preventScroll:true})
      const range=document.createRange();range.setStart(first.firstChild!,0);range.setEndAfter(last)
      const selected=getSelection()!;selected.removeAllRanges();selected.addRange(range)
      document.dispatchEvent(new Event('selectionchange'))
    })
    await expect(bar(page)).toHaveCount(0)
    await select(content,'a pencil');await bar(page).getByRole('textbox').fill('Keep when scrolling')
    await chat.locator('.transcript').evaluate(node=>node.scrollTop=0)
    await expect(bar(page)).toHaveCount(0)
    await expect(draft).toHaveValue('Owner draft remains\n\n> a pencil\n\nKeep when scrolling')
    expect(studio.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
    expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
  })
})

test('switching linked sessions saves each quote with its own chat and sends only to the selected source session',async({hq})=>{
  await embedded(hq,async({studio,draft,content,chat})=>{
    const {page,server}=hq
    studio.threads.set('jasper-proof',structuredClone(studio.threads.get('jasper-main')!))
    studio.titles.set('jasper-proof','Sample review')
    await draft.fill('Main owner draft')
    await select(content,'a pencil');await bar(page).getByRole('textbox').fill('Main owner quote')
    await chat.getByRole('button',{name:'Chats',exact:true}).click()
    await expect(bar(page)).toHaveCount(0)
    await chat.getByRole('button',{name:'Sample review',exact:true}).click()
    await expect(draft).toBeFocused();await expect(draft).toHaveValue('')
    await draft.fill('Review owner draft')
    const review=chat.locator('.assistant .markdown').filter({hasText:'Bring both samples'}).first()
    await select(review,'white card');await bar(page).getByRole('button',{name:'Quote',exact:true}).click()
    await expect(draft).toBeFocused();await expect(draft).toHaveValue('Review owner draft\n\n> white card\n\n')
    await chat.getByRole('button',{name:'Back to Jasper',exact:true}).click()
    await expect(draft).toBeFocused()
    await expect(draft).toHaveValue('Main owner draft\n\n> a pencil\n\nMain owner quote')
    await chat.getByRole('button',{name:'Chats',exact:true}).click()
    await chat.getByRole('button',{name:'Sample review',exact:true}).click()
    await expect(draft).toHaveValue('Review owner draft\n\n> white card\n\n')
    await select(review,'a pencil');await bar(page).getByRole('textbox').fill('Review only reply')
    await bar(page).getByRole('textbox').press('Enter');await expect(bar(page)).toHaveCount(0)
    await expect(draft).toBeFocused()
    await expect.poll(()=>studio.calls.filter(c=>c.method==='prompt.submit').at(-1)?.params).toMatchObject({session_id:'jasper-proof',text:'> a pencil\n\nReview only reply'})
    expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
    await chat.getByRole('button',{name:'Back to Jasper',exact:true}).click()
    await expect(draft).toHaveValue('Main owner draft\n\n> a pencil\n\nMain owner quote')
  })
})

test('embedded inline failure returns text to its own draft and preserves staged attachments',async({hq})=>{
  await embedded(hq,async({studio,draft,content,chat})=>{
    const {app,page,dir,server}=hq
    await draft.fill('Existing embedded draft')
    const file=join(dir,'fictional-owner-note.txt');await writeFile(file,'Fictional file for Studio only')
    await app.evaluate(({dialog},file)=>{dialog.showOpenDialog=async()=>({canceled:false,filePaths:[file]})},file)
    await chat.getByRole('button',{name:'Attach files',exact:true}).click()
    await expect(chat).toContainText('fictional-owner-note.txt')
    await select(content,'a pencil');await bar(page).getByRole('textbox').fill('Inline only')
    studio.failNext=true
    await bar(page).getByRole('textbox').press('Enter')
    await expect(bar(page)).toHaveCount(0)
    await expect(draft).toHaveValue('> a pencil\n\nInline only\nExisting embedded draft')
    await expect(chat).toContainText('fictional-owner-note.txt')
    await expect(chat.getByRole('alert')).toContainText('Please try again')
    await select(content,'white card');await bar(page).getByRole('textbox').fill('Independent retry')
    await bar(page).getByRole('textbox').press('Enter')
    await expect(bar(page)).toHaveCount(0)
    await expect(draft).toHaveValue('> a pencil\n\nInline only\nExisting embedded draft')
    await expect(chat).toContainText('fictional-owner-note.txt')
    expect(studio.calls.filter(c=>c.method==='prompt.submit').at(-1)?.params.text).toBe('> white card\n\nIndependent retry')
    expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
  })
})

test('embedded streaming selection stays stable during drag, queues through its owner and catches up on dismissal',async({hq})=>{
  await embedded(hq,async({studio,draft,chat})=>{
    const {page,server}=hq
    await draft.fill('Keep draft while queuing')
    studio.send('jasper','jasper-main','message.start',{},'embedded-quote-stream')
    const text='A stable selection in a streaming answer.'
    studio.send('jasper','jasper-main','message.delta',{text,offset:0,segment:1},'embedded-quote-stream')
    const content=chat.locator('.assistant .markdown').last()
    await expect(content).toContainText('A stable selection')
    const rect=(await content.boundingBox())!
    await page.mouse.move(rect.x+3,rect.y+10);await page.mouse.down()
    await page.mouse.move(rect.x+110,rect.y+10,{steps:10})
    studio.send('jasper','jasper-main','message.delta',{text:' New words arrive.',offset:text.length,segment:1},'embedded-quote-stream')
    await page.mouse.up();await expect(bar(page)).toBeVisible()
    const excerpt=await page.evaluate(()=>getSelection()!.toString())
    expect(excerpt).not.toBe('')
    await bar(page).getByRole('textbox').fill('Queue this reply')
    await expect(bar(page).getByRole('button',{name:'Queue message',exact:true})).toBeEnabled()
    await bar(page).getByRole('textbox').press('Enter')
    await expect(bar(page)).toHaveCount(0)
    await expect(draft).toHaveValue('Keep draft while queuing')
    expect(studio.calls.filter(c=>c.method==='prompt.submit').at(-1)?.params).toMatchObject({text:'> '+excerpt+'\n\nQueue this reply',queued:true})
    expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
    await expect(content).toContainText('New words arrive.')
  })
})

test('embedded read-only and disconnect revoke the bar without losing text or submitting elsewhere',async({hq})=>{
  await embedded(hq,async({studio,remote,draft,content})=>{
    const {page,server}=hq
    await draft.fill('Saved owner draft')
    await select(content,'a pencil');await bar(page).getByRole('textbox').fill('Keep on read-only')
    await remote.evaluate(()=>window.hq.call('gatewayReadOnly',{enabled:true}))
    await expect(bar(page)).toHaveCount(0)
    await expect(draft).toBeDisabled()
    await expect(draft).toHaveValue('Saved owner draft\n\n> a pencil\n\nKeep on read-only')
    await select(content,'white card');await bar(page).getByRole('textbox').fill('Cannot send')
    await expect(bar(page).getByRole('button',{name:'Send reply',exact:true})).toBeDisabled()
    await page.keyboard.press('Escape')
    await expect(draft).toHaveValue('Saved owner draft\n\n> a pencil\n\nKeep on read-only\n\n> white card\n\nCannot send')
    await select(content,'a pencil');await bar(page).getByRole('textbox').fill('Keep offline')
    studio.offline=true
    for(const socket of studio.gateway.clients)socket.terminate()
    await expect(bar(page)).toHaveCount(0)
    // All Gateways redacts the offline transcript and unowned composer. The
    // source's saved text must survive, and reappear only after reopening it.
    await expect.poll(()=>page.evaluate(()=>(JSON.parse(localStorage.getItem('hq.linkedDrafts.v1')??'[]') as [string,{text:string}][]).map(([,draft])=>draft.text))).toContainEqual(expect.stringMatching(/Keep offline$/))
    studio.offline=false
    await hq.app.evaluate(({dialog})=>{dialog.showMessageBoxSync=()=>1})
    await remote.evaluate(()=>window.hq.call('gatewayReadOnly',{enabled:false}))
    const away=page.locator('#bot-list').getByRole('region',{name:'Studio',exact:true})
    const retry=away.getByRole('button',{name:'Retry',exact:true})
    if(await retry.isVisible())await retry.click()
    await expect(away.getByRole('button',{name:'Jasper · Studio',exact:true})).toBeVisible()
    await page.locator('#bot-list').getByRole('region',{name:'This Mac',exact:true}).getByRole('button',{name:'Jasper · This Mac',exact:true}).click()
    await expect(page.locator('#composer')).toHaveValue('Home draft untouched')
    await away.getByRole('button',{name:'Jasper · Studio',exact:true}).click()
    await expect(draft).toHaveValue('Saved owner draft\n\n> a pencil\n\nKeep on read-only\n\n> white card\n\nCannot send\n\n> a pencil\n\nKeep offline')
    expect(studio.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
    expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
  })
})

test('file paste and real file drop move quote and reply to only the embedded attachment composer',async({hq})=>{
  await embedded(hq,async({draft,content,chat})=>{
    const {page,dir,server}=hq
    await draft.fill('Existing')
    const refusal=await page.evaluate(async()=>{
      try {await window.hq.call('linkedChat',{action:'pick',token:'not-a-native-file',files:[{path:'/tmp/fictional-owner-note.txt'}]});return 'accepted'}
      catch(error){return String(error)}
    })
    expect(refusal).toContain('Choose a file to attach.')
    await select(content,'a pencil');await bar(page).getByRole('textbox').fill('File context')
    await bar(page).getByRole('textbox').evaluate(node=>{
      const data=new DataTransfer();data.items.add(new File(['Fictional clipboard file'],'pasted-owner.txt',{type:'text/plain'}))
      node.dispatchEvent(new ClipboardEvent('paste',{clipboardData:data,bubbles:true,cancelable:true}))
    })
    await expect(bar(page)).toHaveCount(0)
    await expect(draft).toHaveValue('Existing\n\n> a pencil\n\nFile context')
    await expect(chat).toContainText('pasted-owner.txt')
    const file=join(dir,'dropped-owner.txt');await writeFile(file,'Fictional dropped file')
    await page.evaluate(()=>{const input=document.createElement('input');input.type='file';input.id='quote-drop-fixture';input.hidden=true;document.body.append(input)})
    await page.locator('#quote-drop-fixture').setInputFiles(file)
    await select(content,'white card');await bar(page).getByRole('textbox').fill('Drop context')
    await bar(page).evaluate(node=>{
      const input=document.querySelector<HTMLInputElement>('#quote-drop-fixture')!
      const data=new DataTransfer();data.items.add(input.files![0])
      node.dispatchEvent(new DragEvent('drop',{dataTransfer:data,bubbles:true,cancelable:true}))
    })
    await expect(bar(page)).toHaveCount(0)
    await expect(chat).toContainText('dropped-owner.txt')
    await expect(draft).toHaveValue('Existing\n\n> a pencil\n\nFile context\n\n> white card\n\nDrop context')
    expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
  })
})

test('embedded keyboard, IME, click dismissal and compact bounds use the ordinary bar rules',async({hq},info)=>{
  await embedded(hq,async({draft,content,chat,studio})=>{
    const {page}=hq
    await content.click();await expect(bar(page)).toHaveCount(0)
    await select(content,'a pencil');await page.keyboard.press('Tab')
    const field=bar(page).getByRole('textbox')
    await expect(field).toBeFocused();await field.fill('Keyboard context')
    await field.press('Shift+Enter');await expect(field).toHaveValue('Keyboard context\n')
    await field.evaluate(node=>node.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',isComposing:true,bubbles:true,cancelable:true})))
    expect(studio.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
    await page.keyboard.press('Escape');await expect(bar(page)).toHaveCount(0)
    await expect(content.locator('xpath=ancestor::div[contains(@class,"bubble")][1]')).toBeFocused()
    await draft.fill('Keep during dismissal')
    await select(content,'a pencil');await draft.click();await expect(bar(page)).toHaveCount(0)
    await page.getByRole('button',{name:'Settings',exact:true}).click()
    const settings=page.getByRole('dialog',{name:'Settings',exact:true})
    await settings.getByRole('button',{name:'Typing & shortcuts',exact:true}).click()
    await settings.getByRole('switch',{name:'Send with ⌘ Return',exact:true}).click()
    await page.keyboard.press('Escape')
    await select(content,'white card');await bar(page).getByRole('textbox').fill('Command only')
    await bar(page).getByRole('textbox').press('Enter')
    await expect(bar(page).getByRole('textbox')).toHaveValue('Command only\n')
    expect(studio.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
    await bar(page).getByRole('textbox').press('Meta+Enter');await expect(bar(page)).toHaveCount(0)
    await expect(chat.locator('.assistant .markdown').last()).toContainText('Command only')
    await hq.resize(520,500)
    await page.emulateMedia({colorScheme:'dark',reducedMotion:'reduce'})
    await select(content,'white card')
    await writeFile(info.outputPath('compact-selection-geometry.json'),JSON.stringify(await page.evaluate(()=>{
      const range=getSelection()?.rangeCount?getSelection()!.getRangeAt(0):undefined
      const root=document.querySelector('.all-gateway-chat .chat')!
      return {selection:getSelection()?.toString(),range:range?.getBoundingClientRect().toJSON(),
        rects:range?Array.from(range.getClientRects(),r=>r.toJSON()):[],
        header:root.querySelector('header')?.getBoundingClientRect().toJSON(),
        log:root.querySelector('[role=log]')?.getBoundingClientRect().toJSON(),
        dock:root.querySelector('.composer-dock')?.getBoundingClientRect().toJSON(),
        folded:document.querySelectorAll('.compact-quote[data-expanded=false]').length}
    }),null,2))
    await page.screenshot({path:info.outputPath('compact-selection-state-dark.png')})
    await expect(bar(page)).toBeVisible()
    const bounds=(await bar(page).boundingBox())!
    expect(bounds.x).toBeGreaterThanOrEqual(0);expect(bounds.x+bounds.width).toBeLessThanOrEqual(520)
    await page.screenshot({path:info.outputPath('compact-dark.png')})
    // Exercise a person's drag on the visible source while a quote stays folded,
    // not just a programmatically constructed Range behind the sticky header.
    const excerpt=await page.evaluate(()=>getSelection()!.getRangeAt(0).getBoundingClientRect().toJSON())
    await page.keyboard.press('Escape')
    await page.mouse.move(excerpt.left+1,excerpt.top+excerpt.height/2)
    await page.mouse.down()
    await page.mouse.move(excerpt.right-1,excerpt.top+excerpt.height/2,{steps:10})
    await page.mouse.up()
    await expect(bar(page)).toBeVisible()
    await bar(page).getByRole('textbox').fill('Visible compact selection')
    await bar(page).getByRole('textbox').press('Meta+Enter')
    await expect(bar(page)).toHaveCount(0)
    await expect.poll(()=>studio.calls.filter(c=>c.method==='prompt.submit').at(-1)?.params.text).toBe('> white card\n\nVisible compact selection')
    await expect(chat.locator('.compact-quote')).toHaveCount(2)
    await expect(chat).toContainText('Jasper')
  })
})

test('file handoff while an inline receipt is pending keeps text in place and explains the busy composer',async({hq})=>{
  await embedded(hq,async({studio,draft,content,chat})=>{
    const {page}=hq
    const answer=studio.answer.bind(studio)
    let release!:()=>void
    const held=new Promise<void>(resolve=>{release=resolve})
    studio.answer=(profile,method,params)=>method==='prompt.submit'?held.then(()=>answer(profile,method,params)):answer(profile,method,params)
    try {
      await draft.fill('Existing owner draft')
      await select(content,'a pencil')
      const field=bar(page).getByRole('textbox')
      await field.fill('Pending owner reply');await field.press('Enter')
      await expect(field).toHaveJSProperty('readOnly',true)
      await field.evaluate(node=>{
        const data=new DataTransfer();data.items.add(new File(['Fictional pending file'],'pending-owner.txt',{type:'text/plain'}))
        node.dispatchEvent(new ClipboardEvent('paste',{clipboardData:data,bubbles:true,cancelable:true}))
      })
      await expect(field).toHaveValue('Pending owner reply')
      await expect(draft).toHaveValue('Existing owner draft')
      await expect(chat.getByRole('alert')).toContainText('Wait for this reply to finish.')
      await page.locator('#bot-list').getByRole('region',{name:'This Mac',exact:true}).getByRole('button',{name:'Jasper · This Mac',exact:true}).click()
      await expect(page.locator('#composer')).toHaveValue('Home draft untouched')
    } finally {release()}
    await expect(bar(page)).toHaveCount(0)
    await page.locator('#bot-list').getByRole('region',{name:'Studio',exact:true}).getByRole('button',{name:'Jasper · Studio',exact:true}).click()
    await expect(draft).toHaveValue('> a pencil\n\nPending owner reply\nExisting owner draft')
  })
})

test('embedded connection replacement saves an unsent bar reply for the original signed-in owner',async({hq})=>{
  await embedded(hq,async({draft,content})=>{
    const {page,server}=hq
    await draft.fill('Owner text')
    await select(content,'a pencil');await bar(page).getByRole('textbox').fill('Review after reconnect')
    await page.evaluate(address=>window.hq.call('gatewayAdd',{address,name:'Studio'}),base)
    await expect(bar(page)).toHaveCount(0)
    await page.locator('#bot-list').getByRole('region',{name:'This Mac',exact:true}).getByRole('button',{name:'Jasper · This Mac',exact:true}).click()
    await expect(page.locator('#composer')).toHaveValue('Home draft untouched')
    await page.locator('#bot-list').getByRole('region',{name:'Studio',exact:true}).getByRole('button',{name:'Jasper · Studio',exact:true}).click()
    await expect(draft).toHaveValue('Owner text\n\n> a pencil\n\nReview after reconnect')
    expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
  })
})

test('linked modal selection is interactive in its own dialog and duplicate-name gateways never share replies',async({hq})=>{
  const {page,server}=hq, a=await clawGateway(false), b=await clawGateway(false)
  try {
    await jasper(page);await page.locator('#composer').fill('Main draft untouched')
    for(const [fixture,name] of [[a,'Gateway A'],[b,'Gateway B']] as const) {
      fixture.methods['agents.list']=()=>({defaultId:'main',mainKey:'main',agents:[{id:'main',identity:{name:'Jasper'}}]})
      await page.evaluate(({address,name})=>window.hq.call('openClawAdd',{address,name,method:'token',secret:'fictional-token',stayInPicker:true}),{address:fixture.address,name})
    }
    await page.getByRole('button',{name:'Search',exact:true}).click()
    const search=page.getByRole('dialog',{name:'Search',exact:true}).getByRole('combobox')
    await search.fill('Add Bots from gateways');await search.press('Enter')
    const picker=page.getByRole('dialog',{name:'Add Bots from gateways',exact:true})
    for(const name of [/Jasper.*Gateway A/,/Jasper.*Gateway B/])await picker.getByRole('switch',{name}).click()
    await page.getByRole('button',{name:'Done',exact:true}).click()
    const row=(name:string)=>page.getByTitle('Jasper · @main · Gateway '+name,{exact:true})
    const chat=page.locator('dialog.linked-chat'), draft=chat.locator('#linked-composer')
    await row('A').click();await expect(draft).toBeEnabled();await draft.fill('A only')
    await page.keyboard.press('Escape')
    await row('B').click();await expect(draft).toBeEnabled();await draft.fill('B only')
    await select(chat.locator('.assistant .markdown').first(),'proofs')
    await expect(bar(page)).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(bar(page)).toHaveCount(0);await expect(chat).toBeVisible();await expect(draft).toHaveValue('B only')
    await select(chat.locator('.assistant .markdown').first(),'proofs')
    await expect(bar(page)).toBeVisible()
    expect(await bar(page).evaluate(node=>node.closest('dialog')?.classList.contains('linked-chat'))).toBe(true)
    await page.keyboard.press('Tab');await expect(bar(page).getByRole('textbox')).toBeFocused()
    await bar(page).getByRole('textbox').fill('Reply for B only')
    await bar(page).getByRole('textbox').press('Enter');await expect(bar(page)).toHaveCount(0)
    await expect(draft).toHaveValue('B only')
    expect(b.calls.filter(c=>c.method==='chat.send').at(-1)?.params).toMatchObject({sessionKey:clawSession,message:'> proofs\n\nReply for B only'})
    expect(a.calls.filter(c=>c.method==='chat.send')).toHaveLength(0)
    expect(server.calls.filter(c=>c.method==='prompt.submit')).toHaveLength(0)
    await page.keyboard.press('Escape');await row('A').click();await expect(draft).toHaveValue('A only')
    await page.keyboard.press('Escape');await expect(page.locator('#composer')).toHaveValue('Main draft untouched')
  } finally {a.close();b.close()}
})
