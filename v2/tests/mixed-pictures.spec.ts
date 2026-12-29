import { createHash } from 'node:crypto'
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { test, expect } from './support/fixture'
import { linkedHistory } from './support/linked-history'
import { mixedPictures } from './support/mixed-pictures'

test.use({withAgent:true})

// Own chat, normal history, live start, reload, Copy and Find exercise actual
// main/renderer projection. Image files are created solely inside fixture HOME.
test('owner mixed shape: own chat keeps two photos and words apart from its process note', async ({hq:{page,server,dir,resize}},info) => {
  const paths:string[] = []
  for (const [i,color] of ['#4d7c8a','#c98b45'].entries()) {
    const png = await page.evaluate(color => {
      const canvas = document.createElement('canvas'); canvas.width=160; canvas.height=110
      const ctx = canvas.getContext('2d')!
      ctx.fillStyle='#eee9e1'; ctx.fillRect(0,0,160,110)
      ctx.fillStyle=color; ctx.beginPath(); ctx.arc(80,55,32,0,Math.PI*2); ctx.fill()
      return canvas.toDataURL('image/png').split(',')[1]
    },color)
    const bytes=Buffer.from(png,'base64')
    const root=join(dir,'.hermes/profiles/jasper/cache/documents/native-inputs',createHash('sha256').update(bytes).digest('hex'))
    await mkdir(root,{recursive:true}); await writeFile(join(root,`${i+1}.png`),bytes)
    paths.push(join(root,`${i+1}.png`))
  }
  server.threads.set('jasper-main',[mixedPictures(paths)])
  await page.locator('.bot-button[data-profile="jasper"]').click()
  const user=page.locator('.chat .message.user')
  const notes=page.locator('.chat details.chat-update').filter({hasText:'Background task finished'})
  await expect(user.locator('.user-content')).toHaveText('The dots stay.')
  await expect(user.locator('img')).toHaveCount(2)
  await expect.poll(()=>user.locator('img').evaluateAll(all=>all.map(el=>(el as HTMLImageElement).naturalWidth))).toEqual([160,160])
  await expect(notes).toHaveCount(1)
  await expect(notes).not.toHaveAttribute('open','')
  await expect(notes.locator('img,.file-chip')).toHaveCount(0)
  await expect(user).not.toContainText(/User message|Internal notification|Image attached|screenshot|proc_sample|native-inputs/)
  await page.evaluate(()=>{navigator.clipboard.writeText=async text=>{(window as any).copiedSample=text}})
  await user.locator('.user-content').click({button:'right'})
  await page.getByRole('menuitem',{name:'Copy',exact:true}).click()
  await expect.poll(()=>page.evaluate(()=>(window as any).copiedSample)).toBe('The dots stay.')
  await page.getByText('Copied to clipboard',{exact:true}).click()
  await user.locator('.user-content').click({button:'right'})
  await page.getByRole('menuitem',{name:'Reply',exact:true}).click()
  await expect(page.locator('.quote-preview')).toContainText('The dots stay.')
  await expect(page.locator('.quote-preview')).not.toContainText(/User message|Internal notification|Image attached|proc_sample/)
  await page.getByRole('button',{name:'Cancel reply',exact:true}).click()
  await user.locator('.user-content').click({button:'right'})
  // Mixed physical turns already forbid history revision; do not make a
  // partial edit/retry capable of replacing the neighbouring machine notice.
  await expect(page.getByRole('menuitem',{name:'Use in draft…',exact:true})).toHaveCount(0)
  await expect(page.getByRole('menuitem',{name:'Edit and resend',exact:true})).toHaveCount(0)
  await expect(page.getByRole('menuitem',{name:'Regenerate reply',exact:true})).toHaveCount(0)
  await page.keyboard.press('Escape')
  await page.getByRole('button',{name:'Chat actions',exact:true}).click()
  await page.getByRole('menuitem',{name:/^Find in chat/}).click()
  const find=page.getByRole('textbox',{name:'Find in chat'})
  await find.fill('dots stay'); await expect(page.locator('.find-bar [role=status]')).toHaveText('1 / 1')
  await find.fill('Internal notification'); await expect(page.locator('.find-bar [role=status]')).toHaveText('0')
  await find.press('Escape')
  await resize(900,850)
  await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'})
  await page.mouse.move(0,0)
  await page.screenshot({path:info.outputPath('owner-mixed-fixed.png'),scale:'css'})
  await page.reload()
  await expect(user.locator('.user-content')).toHaveText('The dots stay.')
  await expect(user.locator('img')).toHaveCount(2)
  const live=mixedPictures(paths,'Keep the blue dot.',72)
  server.threads.get('jasper-main')!.push(live)
  server.active.set('jasper-main','demo-live')
  server.send('jasper','jasper-main','message.start',live,'demo-live')
  await expect(user.locator('.user-content')).toHaveText(['The dots stay.','Keep the blue dot.'])
  await expect(notes).toHaveCount(2)
  server.send('jasper','jasper-main','message.complete',{text:'Ready.'},'demo-live')
  server.active.delete('jasper-main')
  await page.reload()
  await expect(user.locator('.user-content')).toHaveText(['The dots stay.','Keep the blue dot.'])
  await expect(user.last().locator('img')).toHaveCount(2)
})

test('owner mixed shape: another gateway keeps both image references on the person live and on reopen', async ({hq},info) => {
  const linked=await linkedHistory(hq,[mixedPictures()])
  try {
    const user=linked.chat.locator('.message.user')
    const notes=linked.chat.locator('details.chat-update').filter({hasText:'Background task finished'})
    await expect(user.locator('.user-content')).toHaveText('The dots stay.')
    await expect(user.locator('.file-chip strong')).toHaveText(['one.png','two.png'])
    await expect(notes).toHaveCount(1)
    await expect(notes).not.toHaveAttribute('open','')
    await expect(notes.locator('img,.file-chip')).toHaveCount(0)
    await expect(user).not.toContainText(/User message|Internal notification|Image attached|screenshot|proc_sample|\/srv\/demo/)
    const live=mixedPictures(undefined,'Keep the blue dot.',72)
    linked.studio.threads.get('jasper-main')!.push(live)
    linked.studio.active.set('jasper-main','demo-live')
    linked.studio.send('jasper','jasper-main','message.start',live,'demo-live')
    await expect(user.locator('.user-content')).toHaveText(['The dots stay.','Keep the blue dot.'])
    await expect(notes).toHaveCount(2)
    linked.studio.send('jasper','jasper-main','message.complete',{text:'Ready.'},'demo-live')
    linked.studio.active.delete('jasper-main')
    await hq.page.keyboard.press('Escape')
    await hq.page.getByTitle('Jasper · @jasper · Studio',{exact:true}).click()
    await expect(user.locator('.user-content')).toHaveText(['The dots stay.','Keep the blue dot.'])
    await expect(user.last().locator('.file-chip strong')).toHaveText(['one.png','two.png'])
    await expect(notes).toHaveCount(2)
    await hq.page.screenshot({path:info.outputPath('owner-mixed-linked-fixed.png'),scale:'css'})
    expect(linked.studio.calls.some(call=>call.method==='prompt.submit')).toBe(false)
  } finally {linked.close()}
})
