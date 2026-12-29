import {test,expect} from './support/fixture'
import {quoteSubmission} from '../src/shared/quoteProvenance'
import {quoteCandidates} from '../src/shared/selectionQuotes'

const original='Fictional studio: choose the darker brass sample.'
const legacy='> choose the darker brass sample.\n\nLegacy matched answer.'
const absent='> These words are not in an earlier message.\n\nLegacy unmatched answer.'
const otherDevice='> Quotation created on another device.\n\nRemote-device answer.'
const typedDevice='> choose the darker brass sample.\n\nTyped on another device.'
const seedID='00000000-0000-4000-8000-000000000001'
test.use({visualReferences:true})

test('retyping an app-generated draft quote with identical bytes does not inherit provenance',async({hq:{page,server}})=>{
  await page.locator('.bot-button[data-profile="jasper"]').click()
  const content=page.locator('.chat .assistant .markdown').filter({hasText:'Bring both samples'}).first()
  await content.scrollIntoViewIfNeeded()
  await content.evaluate(node=>{
    const walk=document.createTreeWalker(node,NodeFilter.SHOW_TEXT)
    let target:Node|null
    while((target=walk.nextNode())){
      const at=target.textContent!.indexOf('a pencil')
      if(at<0)continue
      const range=document.createRange();range.setStart(target,at);range.setEnd(target,at+8)
      node.closest<HTMLElement>('.bubble')!.focus({preventScroll:true})
      const selection=getSelection()!;selection.removeAllRanges();selection.addRange(range)
      document.dispatchEvent(new Event('selectionchange'));return
    }
    throw Error('Missing fictional excerpt')
  })
  await page.locator('.selection-quote-bar').getByRole('button',{name:'Quote',exact:true}).click()
  const draft=page.locator('#composer'), identical=await draft.inputValue()
  expect(identical).toBe('> a pencil\n\n')
  await draft.press('Meta+A');await page.keyboard.insertText(identical)
  await expect(draft).toHaveValue(identical)
  await draft.press('Enter')
  const sent=page.locator('.chat .message.user').filter({hasText:'> a pencil'}).last()
  await expect(sent.locator('.compact-quote')).toHaveCount(0)
  expect(server.calls.filter(c=>c.method==='prompt.submit').at(-1)?.params.text).toBe(identical.trim())
})

for(const scheme of ['light','dark'] as const) test('quote provenance survives reload and app restart — '+scheme,async({hq},info)=>{
  let {page}=hq
  const rows=hq.server.threads.get('jasper-main')!
  rows.push({role:'assistant',content:original,text:original,row_id:100})
  const seed=[legacy,absent,otherDevice,typedDevice]
  seed.forEach((text,i)=>rows.push({role:'user',text,content:text,row_id:101+i,
    ...(i>=2?{display_metadata:{submission_id:quoteSubmission(seedID,text,i===2?quoteCandidates(text):[])}}:{})}))
  await page.locator('.bot-button[data-profile="jasper"]').click()
  await page.emulateMedia({colorScheme:scheme,reducedMotion:'reduce'})
  const bubble=(words:string)=>page.locator('.chat .message.user').filter({hasText:words}).last()
  await expect(bubble('Legacy matched answer.').locator('.compact-quote')).toHaveCount(1)
  await expect(bubble('Legacy unmatched answer.').locator('.compact-quote')).toHaveCount(0)
  // These rows predate this app process: no local receipt or source message exists.
  await expect(bubble('Remote-device answer.').locator('.compact-quote')).toHaveCount(1)
  await expect(bubble('Typed on another device.').locator('.compact-quote')).toHaveCount(0)
  const typed='> choose the darker brass sample.\n\nNew handwritten answer.'
  await page.locator('#composer').fill(typed);await page.locator('#composer').press('Enter')
  await expect(bubble('New handwritten answer.').locator('.compact-quote')).toHaveCount(0)
  await expect(bubble('New handwritten answer.').locator('.user-content blockquote')).toHaveText('choose the darker brass sample.')
  expect(hq.server.calls.filter(c=>c.method==='prompt.submit').at(-1)?.params.text).toBe(typed)
  await expect(page.getByRole('button',{name:'Stop reply',exact:true})).toHaveCount(0)
  const source=page.locator('.chat .message.assistant').filter({hasText:original}).first()
  await source.locator('.bubble').click({button:'right'})
  await page.getByRole('menuitem',{name:'Reply',exact:true}).click()
  const answer='Mixed answer.\n\n> choose the darker brass sample.'
  await page.locator('#composer').fill(answer);await page.locator('#composer').press('Enter')
  await expect(bubble('Mixed answer.').locator('.compact-quote')).toHaveCount(1)
  await expect(bubble('Mixed answer.').locator('.user-content blockquote')).toHaveText('choose the darker brass sample.')
  await expect(bubble('Mixed answer.').locator('.compact-quote-author')).toHaveCount(0)
  const wire=hq.server.calls.filter(c=>c.method==='prompt.submit').at(-1)!
  // Reply is structured: the quoted message is named beside the typed words.
  expect(wire.params.text).toBe(answer)
  expect(wire.params.reply_to).toMatchObject({author:'assistant',row_id:100})
  await expect(page.getByRole('button',{name:'Stop reply',exact:true})).toHaveCount(0)
  await page.reload()
  await expect(bubble('Mixed answer.').locator('.compact-quote')).toHaveCount(1)
  await expect(bubble('New handwritten answer.').locator('.compact-quote')).toHaveCount(0)
  const next=await hq.relaunch();page=next.page
  await expect(bubble('Mixed answer.').locator('.compact-quote')).toHaveCount(1)
  await expect(bubble('New handwritten answer.').locator('.compact-quote')).toHaveCount(0)
  await expect(bubble('Remote-device answer.').locator('.compact-quote')).toHaveCount(1)
  await page.emulateMedia({colorScheme:scheme,reducedMotion:'reduce'})
  await next.resize(520,700)
  await bubble('Mixed answer.').scrollIntoViewIfNeeded()
  await page.screenshot({path:info.outputPath('provenance-'+scheme+'.png'),scale:'css'})
  const quiet=await next.app.evaluate(({BrowserWindow})=>({loaded:process.env.Q_ELECTRON_QUIET_LOADED,windows:BrowserWindow.getAllWindows().map(w=>({opacity:w.getOpacity(),focused:w.isFocused(),focusable:w.isFocusable()}))}))
  if(quiet.loaded==='1')expect(quiet.windows).toEqual([expect.objectContaining({opacity:0,focused:false,focusable:false})])
})
