import {mkdir, writeFile} from 'node:fs/promises'
import {join} from 'node:path'
import {test, expect, jasper} from './support/fixture'
import {seedReview, reviewNames} from './support/chat-tab-review'

test.use({visualReferences:true, visualScale:2, withWorkspace:true})

test('status dots mirror below the type icons without shifting titles, in both rows and appearances', async({hq:{page,server,resize}})=>{
  seedReview(server)
  await resize(1280,800)
  await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'})
  await jasper(page)
  const lower=page.locator('.chat-tabs')
  for(const n of [0,1,2,3]){
    await lower.locator('.chat-tabs-all').click()
    await page.locator('.other-sessions').getByRole('button',{name:new RegExp('^'+reviewNames[n])}).first().click()
  }
  const inspector=page.getByRole('button',{name:'Inspector',exact:true})
  if(await inspector.getAttribute('aria-expanded')==='true')await inspector.click()
  server.send('jasper','jasper-review-2','approval.request',{prompt_id:'bottom-dot-review',description:'Read the fictional sample notes?',choices:['once','deny']})
  server.unreadSessions.add('jasper-review-0')
  server.complete('jasper','A fictional new paper reply.','jasper-review-0')
  await expect(lower.locator('[data-chat="jasper-review-0"] .tab-status')).toHaveAttribute('data-state','Unread')
  await expect(lower.locator('[data-chat="jasper-review-1"] .tab-status')).toHaveAttribute('data-state','Working')
  await expect(lower.locator('[data-chat="jasper-review-2"] .tab-status')).toHaveAttribute('data-state','Needs you')
  const evidence=process.env.HQ_TAB_BOTTOM_EVIDENCE
  if(evidence)await mkdir(evidence,{recursive:true})
  const receipts:unknown[]=[]
  const cdp=await page.context().newCDPSession(page)
  await cdp.send('Emulation.setDeviceMetricsOverride',{width:1280,height:800,deviceScaleFactor:2,mobile:false})
  const neutral=async()=>{await page.locator('#composer').focus();await page.mouse.move(8,400)}
  const shot=async(name:string)=>{
    if(!evidence)return
    const png=await page.screenshot({path:join(evidence,name+'.png'),scale:'device'})
    expect(png.readUInt32BE(16)).toBe(2560);expect(png.readUInt32BE(20)).toBe(1600)
  }
  for(const scheme of ['light','dark'] as const){
    await page.emulateMedia({colorScheme:scheme,reducedMotion:'reduce'})
    await expect(page.locator('html')).toHaveAttribute('data-theme',scheme)
    await lower.locator('[data-chat="jasper-review-3"]').click()
    await neutral()
    await shot('both-rows-'+scheme)
    for(const selected of [false,true]){
      await lower.locator(`[data-chat="jasper-review-${selected?1:3}"]`).click()
    for(const row of ['.window-tabs','.chat-tabs']){
      const tabs=page.locator(row).locator(row==='.window-tabs'?'[role="tab"]':'[data-chat]').filter({has:page.locator('.tab-status')})
      expect(await tabs.count()).toBeGreaterThanOrEqual(3)
      for(let i=0;i<await tabs.count();i++){
        const tab=tabs.nth(i)
        for(const hover of [false,true]){
          await neutral();if(hover)await tab.hover()
          const data=await tab.evaluate(el=>{
            const icon=el.querySelector('.tab-type-icon')!,dot=icon.querySelector('.tab-status')!,label=el.querySelector('.ellipsis')!
            const rect=(node:Element)=>{const r=node.getBoundingClientRect();return {x:r.x,y:r.y,width:r.width,height:r.height}}
            const d=rect(dot),g=rect(icon),t=rect(el),l=rect(label),s=getComputedStyle(dot)
            const ancestors=[]
            for(let a:Element|null=dot.parentElement;a;a=a.parentElement){
              const css=getComputedStyle(a)
              if(['hidden','auto','scroll','clip'].includes(css.overflowX)||['hidden','auto','scroll','clip'].includes(css.overflowY))ancestors.push({rect:rect(a),x:css.overflowX,y:css.overflowY})
            }
            const saved=dot.getAttribute('style');dot.setAttribute('style','display:none')
            const without={tab:rect(el),label:rect(label)}
            if(saved===null)dot.removeAttribute('style');else dot.setAttribute('style',saved)
            return {state:dot.getAttribute('data-state'),icon:g,dot:d,tab:t,label:l,without,ancestors,display:s.display,visibility:s.visibility,ring:s.boxShadow,glyphVisibility:getComputedStyle(icon.querySelector('svg')!).visibility}
          })
          receipts.push({scheme,row,selected,hover,...data})
          expect(data.without).toEqual({tab:data.tab,label:data.label})
          expect(data.dot.width).toBe(7);expect(data.dot.height).toBe(7)
          expect(data.dot.x-data.icon.x).toBe(14)
          const delta=data.dot.y+data.dot.height/2-(data.icon.y+data.icon.height/2)
          expect(delta).toBe(10.5)
          expect(data.dot.y-data.icon.y).toBe(14)
          expect(data.ring).toContain('1px')
          expect(data.visibility).toBe('visible');expect(data.display).not.toBe('none')
          expect(data.dot.y-1).toBeGreaterThanOrEqual(data.tab.y)
          expect(data.dot.y+8).toBeLessThanOrEqual(data.tab.y+data.tab.height)
          for(const a of data.ancestors){
            if(a.x!=='visible'){expect(data.dot.x-1).toBeGreaterThanOrEqual(a.rect.x);expect(data.dot.x+8).toBeLessThanOrEqual(a.rect.x+a.rect.width)}
            if(a.y!=='visible'){expect(data.dot.y-1).toBeGreaterThanOrEqual(a.rect.y);expect(data.dot.y+8).toBeLessThanOrEqual(a.rect.y+a.rect.height)}
          }
          if(hover)expect(data.glyphVisibility).toBe('hidden')
          if(evidence)await writeFile(join(evidence,'geometry-after.json'),JSON.stringify(receipts,null,2))
        }
      }
    }
    }
  }
  await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'})
  const hover=lower.locator('[data-chat="jasper-review-1"]');await hover.hover()
  await shot('hovered-tab')
  const icon=await hover.locator('.tab-type-icon').boundingBox();expect(icon).toBeTruthy()
  if(evidence){
    await page.screenshot({path:join(evidence,'icon-dot-hover-crop.png'),clip:{x:icon!.x-4,y:icon!.y-9,width:32,height:34},scale:'device'})
    await neutral()
    await page.screenshot({path:join(evidence,'icon-dot-crop.png'),clip:{x:icon!.x-4,y:icon!.y-9,width:32,height:34},scale:'device'})
  }
  // All N is a plain text/count action, not an icon canvas; its inline overflow
  // dot deliberately remains inline rather than acquiring tab-icon offsets.
  expect(await lower.locator('.chat-tabs-all .tab-type-icon').count()).toBe(0)
  await cdp.send('Emulation.clearDeviceMetricsOverride')
})

test('pinned tab titles keep several letters with Verdana at 520 pixels using existing row overflow',async({hq:{page,server,resize}})=>{
  seedReview(server);await jasper(page)
  const lower=page.locator('.chat-tabs')
  const inspector=page.getByRole('button',{name:'Inspector',exact:true})
  if(await inspector.getAttribute('aria-expanded')==='true')await inspector.click()
  await page.locator('html').evaluate(el=>el.style.setProperty('--font','Verdana'))
  await resize(520,500)
  const pinned=lower.locator('[data-chat="jasper-review-2"] .ellipsis')
  await expect(pinned).toBeVisible()
  await pinned.locator('..').scrollIntoViewIfNeeded()
  const geometry=await pinned.evaluate(el=>{
    const style=getComputedStyle(el),canvas=document.createElement('canvas'),ctx=canvas.getContext('2d')!
    ctx.font=style.font
    return {width:el.getBoundingClientRect().width,minimum:ctx.measureText('Line…').width,font:style.fontFamily,viewport:innerWidth,track:getComputedStyle(document.querySelector('.chat-track')!).overflowX}
  })
  const evidence=process.env.HQ_TAB_BOTTOM_EVIDENCE
  if(evidence){await mkdir(evidence,{recursive:true});await writeFile(join(evidence,'verdana-title.json'),JSON.stringify(geometry,null,2))}
  expect(geometry.font).toContain('Verdana');expect(geometry.viewport).toBe(520)
  expect(geometry.width).toBeGreaterThanOrEqual(geometry.minimum)
  expect(geometry.track).toBe('auto')
  if(evidence)await page.screenshot({path:join(evidence,'verdana-520.png'),scale:'device'})
})
