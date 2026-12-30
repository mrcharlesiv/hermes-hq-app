import assert from 'node:assert/strict'
import test from 'node:test'
import { browserWindow } from './support/allGatewayRenderer'

const ivy = {name:'Ivy',profile:'ivy',row:'ivy-row',unread:0,working:false}
const peer = {name:'Peer',id:'peer',state:'online' as const,row:'p',bots:[ivy]}
const other = {...peer,id:'other',name:'Other'}
const keep = {row:'x',text:'other viewer text'}
const key = (id:string,profile='ivy')=>JSON.stringify([id,profile])
for(const reason of ['withdrawal','removed'])
  test('selected title, pending click and draft copies leave both viewers: '+reason,async()=>{
    const viewers=[browserWindow(),browserWindow()]
    for (const w of viewers) {
      w.state.gatewayTabs.gateways=[peer,other]
      w.api.useAllGateways();w.publish([peer,other])
      w.set({allGatewayTarget:{target:{id:'peer',profile:'ivy'},title:'old title',bot:ivy},
        allGatewayDrafts:{[key('peer')]:{row:'ivy-row',text:'old'},[key('peer','moth')]:{row:'m',text:'old too'},[key('other')]:keep}})
      w.publish([{...peer,state:'offline',bots:[]},other]);w.publish([peer,other])
      w.api.openAllGatewayBot(peer,ivy)
    }
    viewers[1].hide(true)
    for (const w of viewers) {
      assert.equal(w.state.allGatewayTarget.title,'old title')
      assert.equal(w.state.allGatewayDrafts[key('peer')].text,'old')
      if(reason==='removed')w.set({gatewayTabs:{...w.state.gatewayTabs,presentation:false,gateways:[other]}})
      else w.withdraw('peer')
    }
    await new Promise(resolve=>setImmediate(resolve))
    for(const w of viewers){
      assert.equal(w.state.allGatewayTarget,undefined)
      assert.equal(w.state.noChat,true)
      assert.deepEqual(w.state.allGatewayDrafts,{[key('other')]:keep})
    }
  })
