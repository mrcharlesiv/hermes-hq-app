import { useState } from 'react'
import { cancelAllGatewayOpen, openAllGatewayBot, retryAllGateways } from '../allGateways'
import { get, modal, useHQ } from '../store'
import { uiText } from '../shared/localization'
import { Dialog, Row, Section } from './ui'
import { LinkedFace } from './LinkedBots'
import { Face } from './Face'

export function AllGatewayChatChoice(){
  const sections=useHQ(s=>s.allGatewaySections)
  const home=useHQ(s=>s.gatewayTabs?.id)
  const localBots=useHQ(s=>s.bots)
  const readOnly=useHQ(s=>!!s.host?.readOnly)
  const [row,select]=useState('')
  const source=sections?.find(s=>s.state==='online'&&!s.sleeping&&s.bots.some(b=>b.row===row))
  const bot=source?.bots.find(b=>b.row===row&&!b.profile.startsWith('room:'))
  const close=()=>{cancelAllGatewayOpen();modal()}
  return <Dialog header label={uiText('New Chat With…')} onClose={close} footer={<>
    <button className="secondary" onClick={close}>{uiText('Cancel')}</button>
    <button className="primary" disabled={!bot||!source||(source.id===home&&readOnly)} onClick={()=>{
      // Resolve the current offered incarnation, not a copied name or index.
      const current=get().allGatewaySections?.find(s=>s.id===source?.id&&s.state==='online'&&!s.sleeping)
      const selected=current?.bots.find(b=>b.row===row&&b.profile===bot?.profile)
      if(current&&selected)openAllGatewayBot(current,selected,undefined,undefined,undefined,true)
    }}>{uiText('New Chat')}</button>
  </>}>
    <div className="dialog-body all-gateway-picker">
      <p>{uiText('Choose a Bot')}</p>
      {!sections&&<p role="status">{uiText('Connecting…')}</p>}
      {sections?.map(source=><Section key={source.id} title={source.name}>
        {source.state!=='online'||source.sleeping ? <Row right={source.state==='connecting'||source.sleeping?undefined:
          <button className="secondary" onClick={retryAllGateways}>{uiText('Retry')}</button>}>
          <span role="status">{uiText(source.sleeping?'Sleeping':source.state==='connecting'?'Connecting…':'Offline')}</span>
        </Row> : source.bots.filter(b=>!b.profile.startsWith('room:')).map(bot=><button key={bot.row}
          className="all-gateway-pick" aria-label={bot.name+' · '+source.name+' · @'+bot.profile}
          aria-pressed={row===bot.row} disabled={source.id===home&&readOnly} onClick={()=>select(bot.row)}>
          {source.id===home && localBots.some(local=>local.id===bot.profile)
            ? <Face bot={localBots.find(local=>local.id===bot.profile)!} size={28}/>
            : <LinkedFace bot={bot} source={source.id} size={28}/>}<span className="all-gateway-pick-copy"><strong>{bot.name}</strong><small>{source.name+' · @'+bot.profile}</small></span>
        </button>)}
        {source.state==='online'&&!source.bots.some(b=>!b.profile.startsWith('room:'))&&<p>{uiText('No Bots')}</p>}
      </Section>)}
    </div>
  </Dialog>
}
