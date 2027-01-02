import {mkdir} from 'node:fs/promises'
import {join} from 'node:path'
import type {Page} from '@playwright/test'
import {test,expect,jasper} from './support/fixture'
import {reviewNames,seedReview} from './support/chat-tab-review'
test.use({visualReferences:true,visualScale:2,withWorkspace:true})
const tabSelector='.window-tabs [role="tab"], .chat-tabs [data-chat], .chat-tabs .main-tab'
async function geometry(page:Page){return page.locator(tabSelector).evaluateAll(nodes=>nodes.map(el=>{
 const r=el.getBoundingClientRect(),label=el.querySelector('.ellipsis')??el.querySelector('.window-label'),lr=label?.getBoundingClientRect()
 // Hover/focus may legitimately scroll a crowded strip to reveal its target.
 // Compare content coordinates, preserving every width and title assertion.
 const scroll=el.closest('.window-tabs, .chat-track')?.scrollLeft??0
 return {text:el.textContent,x:r.x+scroll,y:r.y,width:r.width,height:r.height,labelX:lr?lr.x+scroll:undefined,labelWidth:lr?.width,client:label?.clientWidth,scroll:label?.scrollWidth}
}))}
async function neutral(page:Page){await page.locator('#composer').focus();await page.mouse.move(8,400)}
async function closeInspector(page:Page){const button=page.getByRole('button',{name:'Inspector',exact:true});if(await button.getAttribute('aria-expanded')==='true')await button.click()}
async function open(page:Page,n:number){await page.locator('.chat-tabs-all').click();await page.locator('.other-sessions').getByRole('button',{name:new RegExp('^'+reviewNames[n])}).first().click();await expect(page.locator(`[data-chat="jasper-review-${n}"]`)).toHaveAttribute('aria-current','true')}

test('shared tab anatomy stays still on hover and keyboard focus in both rows, including truncated names and status changes',async({hq:{page,server,resize}})=>{
 seedReview(server);server.titles.set('jasper-review-3','A');server.titles.set('jasper-review-4','An intentionally very long fictional print proof title that must truncate')
 await resize(1280,800);await page.emulateMedia({reducedMotion:'reduce'});await jasper(page)
 for(const n of [3,4,5,6]){
  await page.locator('.chat-tabs-all').click();await page.locator('.other-sessions').getByRole('button',{name:new RegExp('^'+server.titles.get('jasper-review-'+n))}).first().click()
 }
 await closeInspector(page);await neutral(page)
 const tabs=page.locator(tabSelector),count=await tabs.count();expect(count).toBeGreaterThan(7)
 for(let i=0;i<count;i++){
  await neutral(page);const before=await geometry(page),tab=tabs.nth(i)
  const scrollBefore=await page.locator('.chat-track').evaluate(el=>el.scrollLeft)
  await tab.hover()
  const scrollAfter=await page.locator('.chat-track').evaluate(el=>el.scrollLeft)
  if(scrollBefore!==scrollAfter)console.log('Tab geometry scroll',JSON.stringify({target:await tab.textContent(),before:scrollBefore,after:scrollAfter}))
  expect(await geometry(page)).toEqual(before)
  await expect(tab.locator('.tab-type-icon > svg')).toHaveCount(1)
  await tab.focus();await page.mouse.move(8,400);expect(await geometry(page)).toEqual(before)
  await neutral(page);expect(await geometry(page)).toEqual(before)
 }
 const lower=page.locator('.chat-tabs'),main=lower.locator('.main-tab')
 await main.hover();await expect(main.locator('.tab-type-icon > svg')).toBeVisible();await expect(lower.locator('.chat-tab-main .window-close')).toHaveCount(0)
 await neutral(page);const before=await geometry(page)
 server.active.set('jasper-review-6','new-shape-run');server.send('jasper','jasper-review-6','message.start',{})
 await expect(lower.locator('[data-chat="jasper-review-6"] .tab-status')).toHaveAttribute('data-state','Working');expect(await geometry(page)).toEqual(before)
 const working=lower.locator('[data-chat="jasper-review-6"]');await working.hover()
 const close=working.locator('..').locator('.window-close');await expect(close).toHaveCSS('opacity','1')
 await expect(working.locator('.tab-type-icon > svg')).toHaveCSS('visibility','hidden');await expect(working.locator('.tab-status')).toBeVisible()
 const clear=await close.evaluate(el=>{const r=el.getBoundingClientRect();return document.elementFromPoint(r.x+r.width/2,r.y+r.height/2)?.closest('.window-close')===el});expect(clear).toBe(true)
 expect(await close.boundingBox()).toMatchObject({width:20,height:20})
 for(const scheme of ['light','dark'] as const){
  await page.emulateMedia({colorScheme:scheme,reducedMotion:'reduce',contrast:'more'})
  for(const look of ['standard','paper','cool']){
   await page.locator('html').evaluate((el,look)=>{el.setAttribute('data-ui-look',look);el.setAttribute('data-contrast','high')},look)
   await expect(working.locator('.tab-status')).toBeVisible()
   expect(await lower.evaluate(el=>getComputedStyle(el).backgroundColor)).not.toBe('rgba(0, 0, 0, 0)')
  }
 }
 await resize(520,500);await expect(lower).toBeVisible();await lower.locator('.chat-track').hover();await page.mouse.wheel(250,0)
 await expect(lower.locator('.chat-tabs-all')).toBeVisible()
 const height=await lower.evaluate(el=>el.getBoundingClientRect().height)
 await page.addStyleTag({content:'.window-tabs,.chat-tabs{--type-control:26px;--type-caption:24px}'});
 expect(await lower.evaluate(el=>el.getBoundingClientRect().height)).toBe(height)
 await expect(lower.locator('.main-tab')).toHaveCSS('font-size','26px')
})

test('owner review: seven true tabs, shared status icons, hover, Bot Chat, narrow and dark at device scale two',async({hq:{page,server,resize}})=>{
 seedReview(server);await resize(1280,800);await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'});await jasper(page)
 const cdp=await page.context().newCDPSession(page)
 await cdp.send('Emulation.setDeviceMetricsOverride',{width:1280,height:800,deviceScaleFactor:2,mobile:false})
 expect(await page.evaluate(()=>devicePixelRatio)).toBe(2)
 const evidence=process.env.HQ_CHAT_TAB_EVIDENCE
 const shot=async(name:string)=>{await neutral(page);if(evidence){await mkdir(evidence,{recursive:true});const image=await page.screenshot({path:join(evidence,name+'.png'),scale:'device'});expect(image.readUInt32BE(16)).toBe(2560);expect(image.readUInt32BE(20)).toBe(1600)}}
 const inspector=page.getByRole('button',{name:'Inspector',exact:true});if(await inspector.getAttribute('aria-expanded')==='true')await inspector.click()
 await page.locator('.window-tabs').getByRole('tab',{name:'Jasper',exact:true}).press('Shift+F10');await page.getByRole('menuitem',{name:'Pin tab',exact:true}).click()
 for(const n of [3,4,5,6,1,2])await open(page,n)
 server.send('jasper','jasper-review-2','approval.request',{prompt_id:'layout-review',description:'Read the fictional sample notes?',choices:['once','deny']})
 await expect(page.locator('[data-chat="jasper-review-2"] .tab-status')).toHaveAttribute('data-state','Needs you')
 await open(page,0);await open(page,3);await closeInspector(page)
 server.unreadSessions.add('jasper-review-0');server.complete('jasper','A fictional new paper reply.','jasper-review-0')
 const lower=page.locator('.chat-tabs');await expect(lower.locator('.chat-track [data-chat]')).toHaveCount(7)
 await expect(lower.locator('[data-chat="jasper-review-0"] .tab-status')).toHaveAttribute('data-state','Unread')
 await shot('seven-selected-middle');await shot('both-rows-light-unhovered')
 const hover=lower.locator('[data-chat="jasper-review-1"]');await hover.hover()
 if(evidence){await page.screenshot({path:join(evidence,'same-tab-hovered.png'),scale:'device'});const icon=await hover.locator('.tab-type-icon').boundingBox();expect(icon).toBeTruthy();await page.screenshot({path:join(evidence,'icon-dot-close-crop.png'),clip:{x:icon!.x-4,y:icon!.y-9,width:icon!.width+12,height:icon!.height+14},scale:'device'})}
 await shot('same-tab-unhovered');await shot('working-needs-unread')
 const upper=page.locator('.window-tabs [role="tab"]').filter({has:page.locator('.tab-status')}).first();await upper.hover()
 if(evidence)await page.screenshot({path:join(evidence,'both-rows-light-hovered.png'),scale:'device'})
 await page.emulateMedia({colorScheme:'dark',reducedMotion:'reduce'});await expect(page.locator('html')).toHaveAttribute('data-theme','dark');await shot('both-rows-dark-unhovered');await upper.hover()
 if(evidence)await page.screenshot({path:join(evidence,'both-rows-dark-hovered.png'),scale:'device'})
 await page.emulateMedia({colorScheme:'light',reducedMotion:'reduce'});await lower.locator('.main-tab').click();await shot('bot-chat-selected')
 await cdp.send('Emulation.clearDeviceMetricsOverride')
 await resize(520,500);await cdp.send('Emulation.setDeviceMetricsOverride',{width:520,height:500,deviceScaleFactor:2,mobile:false});await neutral(page)
 if(evidence)await page.screenshot({path:join(evidence,'narrow.png'),scale:'device'})
 await cdp.send('Emulation.clearDeviceMetricsOverride')
 await resize(1280,800);await cdp.send('Emulation.setDeviceMetricsOverride',{width:1280,height:800,deviceScaleFactor:2,mobile:false})
 while(await lower.locator('.chat-track [data-chat]').count())await lower.locator('.chat-track [data-chat]').first().press('Delete')
 await shot('all-closed');await expect(lower.locator('.main-tab')).toBeVisible();await expect(lower.locator('.window-close')).toHaveCount(0)
 expect(server.calls.filter(c=>c.method==='session.mutate'&&['archive','delete'].includes(String(c.params.operation)))).toHaveLength(0)
})
