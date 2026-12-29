import {fakeInput} from './support/fake-input'
import {test,expect,jasper} from './support/fixture'
import {mkdir,writeFile} from 'node:fs/promises'
import {join} from 'node:path'
import {quoteSubmission} from '../src/shared/quoteProvenance'
import {quoteCandidates} from '../src/shared/selectionQuotes'
import AxeBuilder from '@axe-core/playwright'
const source='**Friday · Studio review**\n\n'+Array.from({length:12},(_,i)=>`${i+1}. Compare the \`brass\` sample under daylight and note the finish before the review.`).join('\n')
const evidence=process.env.HQ_COMPACT_EVIDENCE
test.use({visualReferences:true})
test.beforeEach(async({},info)=>{test.skip(!!process.env.HQ_COMPACT_BASE && info.title!=='compact quote evidence and interactions','Only the before comparison runs on the unchanged renderer.')})
async function shot(page:import('@playwright/test').Page,name:string) {
  if(evidence){
    await mkdir(evidence,{recursive:true})
    if(await page.locator('.toast').isVisible())await page.locator('.toast').click()
    await page.mouse.move(60,70)
    const detail=['before-whole','after-whole','b-whole','expanded','dark'].includes(name)?'Use the second one.':['before-fragment','a-fragment','b-fragment'].includes(name)?'Keep this exact.':undefined
    if(detail){
      const bounds=await page.locator('.chat .message.user').filter({hasText:detail}).last().boundingBox()
      await writeFile(join(evidence,name+'.bounds.json'),JSON.stringify({bounds,viewport:await page.evaluate(()=>({width:innerWidth,height:innerHeight}))}))
    }
    await page.screenshot({path:join(evidence,name+'.png'),scale:'device'})
  }
}
async function openSeeded(page:import('@playwright/test').Page) {
  await page.locator('.bot-button[data-profile="jasper"]').click()
  await expect(page.locator('.chat-title')).toContainText('Jasper')
}
async function stageRealQuote(page:import('@playwright/test').Page,answer:string) {
  const original=page.locator('.chat .message.assistant .bubble').first()
  await original.scrollIntoViewIfNeeded();await original.click({button:'right'})
  await page.getByRole('menuitem',{name:'Reply',exact:true}).click()
  await expect(page.locator('.quote-preview')).toBeVisible()
  await page.locator('#composer').fill(answer)
}
async function sendFragment(page:import('@playwright/test').Page) {
  const content=page.locator('.chat .assistant .markdown').filter({hasText:'note the finish before the review.'}).first()
  await content.locator('li').nth(6).scrollIntoViewIfNeeded()
  const text=await content.evaluate(node=>{
    node.closest<HTMLElement>('.bubble')!.focus({preventScroll:true})
    const items=node.querySelectorAll('li'),range=document.createRange()
    range.setStartBefore(items[5]);range.setEndAfter(items[8])
    const selection=getSelection()!;selection.removeAllRanges();selection.addRange(range)
    document.dispatchEvent(new Event('selectionchange'))
    return selection.toString()
  })
  const field=page.getByRole('textbox',{name:'Reply to this',exact:true})
  await expect(field).toBeVisible()
  await field.fill('Keep this exact.');await field.press('Enter')
  await expect(page.getByRole('button',{name:'Stop reply',exact:true})).toHaveCount(0)
  const sent=page.locator('.chat .user-content').filter({hasText:'Keep this exact.'})
  await expect(sent).toBeVisible();await sent.scrollIntoViewIfNeeded()
  return text.replace(/\r\n?/g,'\n').split('\n').map(line=>'> '+line).join('\n')+'\n\nKeep this exact.'
}
// Screenshot-only B: move the real rendered quote behind its actual reply bubble.
// This is an explicitly labelled fixture prototype, never a saved preference.
async function messenger(page:import('@playwright/test').Page,reply:string,name:string) {
  if(!evidence)return
  const row=page.locator('.chat .message.user').filter({hasText:reply}).last()
  await row.evaluate(node=>{
    const quote=node.querySelector('.compact-quote')!, line=node.querySelector('.bubble-line')!
    quote.classList.add('messenger-quote-prototype');node.insertBefore(quote,line)
  })
  const style=await page.addStyleTag({content:'.messenger-quote-prototype{border:0;border-radius:16px;background:var(--soft);color:var(--muted);max-width:440px;margin:0 20px -9px 0;padding:5px 8px 13px;font-size:13px;line-height:1.4}.messenger-quote-prototype+.bubble-line{z-index:1}.messenger-quote-prototype .compact-quote-text{-webkit-line-clamp:2}'})
  await row.scrollIntoViewIfNeeded();await shot(page,name)
  await row.evaluate(node=>{
    const quote=node.querySelector('.messenger-quote-prototype')!
    quote.classList.remove('messenger-quote-prototype');node.querySelector('.user-content')!.prepend(quote)
  })
  await style.evaluate(node=>(node as Element).remove())
}
test('compact quote evidence and interactions',async({hq:{app,page,server,resize}},info)=>{
  await resize(1100,850)
  const complete=server.complete.bind(server)
  server.complete=(profile,_text,sid)=>complete(profile,'Understood. I will use that sample.',sid)
  const cdp=await page.context().newCDPSession(page)
  await cdp.send('Emulation.setDeviceMetricsOverride',{width:1100,height:850,deviceScaleFactor:2,mobile:false})
  await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'})
  const rows=server.threads.get('jasper-main')!
  rows.push({role:'assistant',text:source,content:source,row_id:100,timestamp:Date.now()/1000})
  await openSeeded(page)
  await page.getByRole('button',{name:'Close details',exact:true}).click()
  const original=page.locator('.chat .assistant').filter({hasText:'Friday · Studio review'}).last()
  await original.locator('.bubble').click({button:'right'})
  await page.getByRole('menuitem',{name:'Reply',exact:true}).click()
  await expect(page.locator('.quote-preview')).toBeVisible()
  await shot(page,process.env.HQ_COMPACT_BASE?'before-composer':'composer-preview')
  const draft=page.locator('#composer')
  await draft.fill('Use the second one.');await draft.press('Enter')
  const sent=page.locator('.chat .user-content').filter({hasText:'Use the second one.'}).last()
  await expect(sent).toBeVisible()
  const request=server.calls.filter(c=>c.method==='prompt.submit').at(-1)!
  // Reply is structured: the words go alone and the quoted message is named beside them.
  expect(request.params.text).toBe('Use the second one.')
  expect(request.params.reply_to).toMatchObject({author:'assistant',row_id:100})
  await expect(page.getByRole('button',{name:'Stop reply',exact:true})).toHaveCount(0)
  await expect(page.getByText('Encrypted recovery unavailable.',{exact:false})).toBeHidden({timeout:15000})
  await sent.scrollIntoViewIfNeeded()
  await shot(page,process.env.HQ_COMPACT_BASE?'before-whole':'after-whole')
  if(!process.env.HQ_COMPACT_BASE){
    await page.emulateMedia({colorScheme:'dark',reducedMotion:'reduce'});await shot(page,'dark')
    await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'})
  }
  if(process.env.HQ_COMPACT_BASE){
    const expected=await sendFragment(page)
    expect(server.calls.filter(c=>c.method==='prompt.submit').at(-1)?.params.text).toBe(expected)
    await shot(page,'before-fragment');return
  }
  await messenger(page,'Use the second one.','b-whole')
  const quote=page.locator('.chat .message.user').filter({hasText:'Use the second one.'}).last().locator('.compact-quote')
  await expect(quote).toHaveAttribute('data-expanded','false')
  await expect(quote).not.toContainText('**')
  expect(await quote.locator('.compact-quote-text').evaluate(n=>n.clientHeight<=parseFloat(getComputedStyle(n).lineHeight)*2+1)).toBe(true)
  await expect(quote.getByRole('button',{name:'Expand quote'})).toHaveCount(1)
  await expect(quote.locator('.compact-quote-main')).toHaveAccessibleName('Go to quoted message')
  const button=quote.locator('.compact-quote-toggle')
  await button.focus();await page.keyboard.press('Enter')
  await expect(button).toHaveAttribute('aria-expanded','true')
  await expect(quote).toContainText('**Friday')
  await quote.scrollIntoViewIfNeeded()
  if(await page.getByRole('button',{name:'Scroll to bottom',exact:true}).isVisible())await page.getByRole('button',{name:'Scroll to bottom',exact:true}).click()
  await shot(page,'expanded')
  await button.press('Enter');await expect(quote).toHaveAttribute('data-expanded','false')
  await button.press('Space');await expect(quote).toHaveAttribute('data-expanded','true')
  await button.click();await expect(quote).toHaveAttribute('data-expanded','false')
  await page.reload();await expect(page.locator('.chat .quoted-context .compact-quote')).toHaveCount(1)
  await expect(page.locator('.chat .user-content').filter({hasText:'Use the second one.'})).toBeVisible()
  await page.locator('.chat .user-content').filter({hasText:'Use the second one.'}).scrollIntoViewIfNeeded()
  await shot(page,'reloaded')
  // Copy still uses the original message, not the cleaned/clamped synopsis.
  await page.evaluate(()=>{navigator.clipboard.writeText=async text=>{Reflect.set(window,'compactCopy',text)}})
  await page.locator('.chat .message.user').filter({hasText:'Use the second one.'}).getByRole('button',{name:'Copy message',exact:true,includeHidden:true}).click({force:true})
  expect(await page.evaluate(()=>Reflect.get(window,'compactCopy'))).toBe(request.params.text)
  const expected=await sendFragment(page)
  expect(server.calls.filter(c=>c.method==='prompt.submit').at(-1)?.params.text).toBe(expected)
  await shot(page,'a-fragment')
  await messenger(page,'Keep this exact.','b-fragment')
  await draft.fill('> first sample\n\nKeep it.\n\n> second sample\n\nChange it.');await draft.press('Enter')
  const interleaved=page.locator('.chat .user-content').filter({hasText:'Change it.'})
  await expect(interleaved.locator('.compact-quote')).toHaveCount(0)
  // Typed quotes are drawn as quotes, never made compact.
  await expect(interleaved.locator('blockquote')).toHaveText(['first sample','second sample'])
  await interleaved.scrollIntoViewIfNeeded()
  await shot(page,'interleaved')
  await page.emulateMedia({colorScheme:'dark',reducedMotion:'reduce'});await shot(page,'dark-interleaved')
  await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'})
  await cdp.send('Emulation.clearDeviceMetricsOverride')
  await resize(520,700)
  await cdp.send('Emulation.setDeviceMetricsOverride',{width:520,height:700,deviceScaleFactor:2,mobile:false})
  await page.addStyleTag({content:'.bubble{font-size:30px!important;line-height:1.5!important}'})
  expect(await interleaved.locator('..').evaluate(n=>parseFloat(getComputedStyle(n).fontSize))).toBeGreaterThanOrEqual(28)
  await interleaved.scrollIntoViewIfNeeded()
  await shot(page,'narrow-200-percent')
  for(const scheme of ['light','dark']) {
    await cdp.send('Emulation.setEmulatedMedia',{features:[{name:'prefers-color-scheme',value:scheme},{name:'prefers-contrast',value:'more'},{name:'prefers-reduced-motion',value:'reduce'}]})
    await expect(page.locator('html')).toHaveAttribute('data-contrast','high')
    const scan=await new AxeBuilder({page}).setLegacyMode(true).include('.compact-quote').withTags(['wcag2a','wcag2aa']).analyze()
    expect(scan.violations).toEqual([])
    await interleaved.scrollIntoViewIfNeeded();await shot(page,'contrast-200-percent-'+scheme)
  }
  const quiet=await app.evaluate(({BrowserWindow})=>({loaded:process.env.Q_ELECTRON_QUIET_LOADED,windows:BrowserWindow.getAllWindows().map(w=>({opacity:w.getOpacity(),focused:w.isFocused(),focusable:w.isFocusable()}))}))
  await writeFile(info.outputPath('quiet.json'),JSON.stringify(quiet))
  if(quiet.loaded==='1')expect(quiet.windows).toEqual([expect.objectContaining({opacity:0,focused:false,focusable:false})])
})

test('metadata jumps only to a unique original and always offers expansion',async({hq:{page,server}})=>{
  const rows=server.threads.get('jasper-main')!
  rows[0].display_metadata={message_id:'original-proof'}
  rows.push({role:'user',text:'My short reply',row_id:200,display_metadata:{reply_to:{message_id:'original-proof',excerpt:'A saved quotation '+ 'detail '.repeat(60)}}})
  rows.push({role:'user',text:'Original is unavailable',row_id:201,display_metadata:{reply_to:{message_id:'missing-proof',excerpt:'Missing original preview'}}})
  await openSeeded(page)
  const saved=page.locator('.chat .message.user').filter({hasText:'My short reply'})
  await expect(saved.getByRole('button',{name:'Go to quoted message'})).toHaveCount(1)
  await saved.getByRole('button',{name:'Expand quote'}).click()
  await expect(saved.locator('.compact-quote')).toHaveAttribute('data-expanded','true')
  await saved.getByRole('button',{name:'Collapse quote'}).click()
  await saved.getByRole('button',{name:'Go to quoted message'}).focus()
  await page.keyboard.press('Enter')
  await expect(page.locator('.chat .message').filter({hasText:'Can you check the plan'}).first()).toBeInViewport()
  const missing=page.locator('.chat .message.user').filter({hasText:'Original is unavailable'})
  await expect(missing.getByRole('button',{name:'Go to quoted message'})).toHaveCount(0)
  await missing.getByRole('button',{name:'Expand quote'}).click()
  await expect(missing.getByRole('button',{name:'Collapse quote'})).toHaveAttribute('aria-expanded','true')
})

test('quote-only, comparisons, fenced code, URL and scroll anchoring',async({hq:{page,server,resize}})=>{
  const rows=server.threads.get('jasper-main')!
  const long='> '+Array(70).fill('A long quotation with the full original words.').join('\n> ')
  const seed=[long,'Anchor below the quote',...Array.from({length:30},(_,i)=>'Following message '+i),'> one line','a > b\n```\n> literal code\n```','> https://example.com/'+ 'x'.repeat(800)]
  seed.forEach((text,i)=>rows.push({role:'user',text,content:text,row_id:300+i,timestamp:Date.now()/1000+i,
    display_metadata:{submission_id:quoteSubmission('00000000-0000-4000-8000-000000000001',text,quoteCandidates(text))}}))
  await openSeeded(page);await resize(700,700)
  const longRow=page.locator('.chat .message').filter({hasText:'A long quotation'}).first()
  const quote=longRow.locator('.compact-quote')
  const anchor=page.locator('.chat .message').filter({hasText:'Anchor below the quote'})
  await anchor.evaluate(async n=>{n.scrollIntoView({block:'start'});await new Promise<void>(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve())))})
  const y=await anchor.evaluate(n=>n.getBoundingClientRect().top)
  // Programmatic activation exercises a quote above the viewport without Playwright scrolling to it first.
  await quote.locator('.compact-quote-toggle').evaluate(n=>(n as HTMLButtonElement).click())
  await expect(quote).toHaveAttribute('data-expanded','true')
  await expect.poll(()=>anchor.evaluate(n=>n.getBoundingClientRect().top)).toBeCloseTo(y,0)
  await quote.locator('.compact-quote-toggle').evaluate(n=>(n as HTMLButtonElement).click())
  await expect.poll(()=>anchor.evaluate(n=>n.getBoundingClientRect().top)).toBeCloseTo(y,0)
  const literal=page.locator('.chat .user-content').filter({hasText:'a > b'})
  await expect(literal.locator('.compact-quote')).toHaveCount(0)
  // A fenced block is drawn as code, and its marker stays.
  await expect(literal.locator('pre code')).toHaveText('> literal code')
  const single=page.locator('.compact-quote').filter({hasText:'one line'})
  expect(await single.evaluate(n=>n.clientHeight)).toBeLessThan(40)
  const url=page.locator('.compact-quote').filter({hasText:'https://example.com/'})
  expect(await url.evaluate(n=>n.scrollWidth<=n.clientWidth)).toBe(true)
})

test.describe('busy compact quotes',()=>{
  test.use({withAgent:true})
  test('queued, sending, follow-up and failed use the same compact block',async({hq:{page,server,resize}})=>{
    const base=server.answer.bind(server)
    let releaseSend:(()=>void)|undefined
    server.answer=(profile,verb,params)=>{
      if(profile==='jasper'&&verb==='prompt.submit'&&String(params.text).includes('Sending answer.'))return new Promise(resolve=>{releaseSend=()=>resolve(base(profile,verb,params))})
      if(profile==='jasper'&&verb==='session.resume'){
        const snap=base(profile,verb,params) as {info:Record<string,unknown>}
        return {...snap,queue_held:false,info:{...snap.info,desktop_protocol:'hermes-gateway-v1'}}
      }
      if(profile==='jasper'&&(verb==='session.redirect'||verb==='session.steer'))return {...params,status:'redirected'}
      return base(profile,verb,params)
    }
    await resize(1100,850);await jasper(page)
    const cdp=await page.context().newCDPSession(page)
    await cdp.send('Emulation.setDeviceMetricsOverride',{width:1100,height:850,deviceScaleFactor:2,mobile:false})
    const draft=page.locator('#composer')
    await stageRealQuote(page,'Sending answer.');await draft.press('Enter')
    const sending=page.locator('.chat .message.user').filter({hasText:'Sending answer.'})
    await expect(sending.locator('.delivery')).toContainText('Sending')
    await expect(sending.locator('.compact-quote')).toHaveCount(1)
    releaseSend?.()
    await expect(sending.locator('.delivery')).toHaveCount(0)
    // Admission settles before the fixture's reply timer. Finish that turn
    // before starting the held run, or its late completion stops the wrong run.
    await expect(page.getByRole('button',{name:'Stop reply'})).toHaveCount(0)
    await draft.fill('hold the proof');await draft.press('Enter')
    await expect(page.getByRole('button',{name:'Stop reply'})).toBeVisible()
    await stageRealQuote(page,'Queue this short answer.')
    await draft.press('Meta+Enter')
    const queued=page.locator('.chat .message.user').filter({hasText:'Queue this short answer.'})
    await expect(queued.locator('.compact-quote')).toHaveCount(1)
    await expect(queued.locator('.delivery')).toContainText('Queued')
    await shot(page,'queued')
    await stageRealQuote(page,'Steer this answer. hold the proof');await draft.press('Enter')
    await expect(page.locator('.chat .message.user').filter({hasText:'Steer this answer.'}).locator('.compact-quote')).toHaveCount(1)
    await expect.poll(()=>server.calls.some(c=>['session.redirect','session.steer','prompt.submit'].includes(c.method)&&String(c.params.text).includes('Steer this answer.'))).toBe(true)
    await page.getByRole('button',{name:'Stop reply'}).click()
    await expect(page.getByRole('button',{name:'Stop reply'})).toHaveCount(0)
    server.failNext=true
    await stageRealQuote(page,'Failed answer.');await draft.press('Enter')
    const failed=page.locator('.chat .message.user').filter({hasText:'Failed answer.'})
    await expect(failed.locator('.compact-quote')).toHaveCount(1)
    await expect(failed.locator('.delivery')).toContainText('try again')
    await failed.getByRole('button',{name:'Expand quote'}).click()
    await expect(failed.getByRole('button',{name:'Collapse quote'})).toHaveAttribute('aria-expanded','true')
  })
  test('attachments and a voice memo preserve the quote through reload',async({hq:{page,server}})=>{
    await jasper(page);await fakeInput(page)
    const draft=page.locator('#composer')
    await stageRealQuote(page,'My short caption.')
    await draft.evaluate(node=>{
      const data=new DataTransfer()
      data.items.add(new File(['Fictional studio attachment'],'sample.txt',{type:'text/plain'}))
      node.dispatchEvent(new ClipboardEvent('paste',{clipboardData:data,bubbles:true,cancelable:true}))
    })
    await page.getByRole('button',{name:'Composer actions'}).click()
    await page.getByRole('menuitem',{name:'Voice memo',exact:true}).click()
    const dialog=page.getByRole('dialog',{name:'Voice memo'})
    await dialog.getByRole('button',{name:'Record voice memo'}).click()
    await expect(dialog.locator('time')).toHaveText(/0:0[1-9]/)
    await dialog.getByRole('button',{name:'Stop recording'}).click()
    await dialog.getByRole('button',{name:'Type transcript'}).click()
    await dialog.getByLabel('Transcript',{exact:true}).fill('The darker sample looks better.')
    await dialog.getByRole('button',{name:'Add to draft'}).click()
    await draft.press('Enter')
    const bubble=page.locator('.chat .message.user').filter({hasText:'My short caption.'})
    await expect(bubble.locator('.compact-quote')).toHaveCount(1)
    await expect(bubble.locator('.memo-indicator')).toHaveCount(1)
    await expect(bubble).toContainText('sample.txt')
    // A structured reply travels beside the words, with its files.
    expect(server.calls.filter(c=>c.method==='prompt.submit').at(-1)?.params.reply_to).toMatchObject({author:'assistant'})
    await page.reload()
    await expect(bubble.locator('.compact-quote')).toHaveCount(1)
    await expect(bubble.locator('.memo-indicator')).toHaveCount(1)
    await bubble.scrollIntoViewIfNeeded();await shot(page,'attachments-memo')
  })
})
