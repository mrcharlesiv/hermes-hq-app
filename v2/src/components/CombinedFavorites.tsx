import { useState } from 'react'
import { ExternalLink } from 'lucide-react'
import { favoriteSourceStatus, type CombinedFavoriteRequest, type FavoriteSourceSnapshot } from '../shared/combinedFavorites'
import type { PageSourceRow } from '../shared/combinedPages'
import { uiText } from '../shared/localization'
import { errorText } from '../shared/identity'
import { toast } from '../store'
import { useGatewayPage } from './gatewayPage'
import { Dialog, Row, Section } from './ui'
import './combinedTasks.css'

const ask = (request: CombinedFavoriteRequest) => window.hq.call('combinedFavorites', request)

/** The gateways of Favorites in a window showing All Gateways. */
export function useFavoriteGateways(enabled: boolean) {
  const page = useGatewayPage<FavoriteSourceSnapshot>('favorites', ask, enabled)
  const own = page.sources?.find(row => row.own)
  // Every other gateway's Bot handles, or nothing for one that is not listed.
  const others = page.sources?.filter(row => !row.own)
    .map(row => ({ handles: (page.snapshots[row.token] as { handles?: string[] } | undefined)?.handles }))
  const show = (request: CombinedFavoriteRequest) => void ask(request).catch(error => {
    toast(errorText(error))
    void page.refresh(true)
  })
  // Another gateway can be chosen only while it answers.
  const ready = (row: PageSourceRow) => row.own || page.snapshots[row.token]?.state === 'online'
  return { ...page, own, others, ready, show }
}
type Gateways = ReturnType<typeof useFavoriteGateways>

/** Asks which gateway is meant. None is chosen beforehand. */
export function FavoriteGateway({ label, note, sources, ready, close, choose }: {
  label: string; note: string; sources?: PageSourceRow[]; ready: (row: PageSourceRow) => boolean; close: () => void; choose: (row: PageSourceRow) => void }) {
  const [token, set] = useState('')
  const row = sources?.find(source => source.token === token)
  return <Dialog label={label} className="qa-dialog" onClose={close} header
    footer={<><button className="secondary" onClick={close}>{uiText('Cancel')}</button>
      <button className="primary" disabled={!row} onClick={() => row && choose(row)}>{uiText('Continue')}</button></>}>
    <div className="qa-form">
      <p>{note}</p>
      <label>{uiText('Gateway')}
        <select className="field" aria-label={uiText('Gateway')} data-focus value={token} onChange={e => set(e.target.value)}>
          <option value="" disabled>{uiText('Choose a gateway')}</option>
          {sources?.map(source => <option key={source.token} value={source.token} disabled={!ready(source)}>{source.name}</option>)}
        </select>
      </label>
    </div>
  </Dialog>
}

/** Every other gateway's favorites, by name. Choosing one shows it in its own window. */
export function OtherFavorites({ gateways, query }: { gateways: Gateways; query: string }) {
  const wanted = query.trim().toLocaleLowerCase()
  return <>
    {gateways.error && <p role="alert">{gateways.error}</p>}
    {gateways.sources?.filter(row => !row.own).map(row => {
      const snapshot = gateways.snapshots[row.token] as FavoriteSourceSnapshot | undefined
      const items = snapshot?.state === 'online' ? snapshot.items.filter(item =>
        (item.name + ' ' + item.type + ' ' + (item.bot ?? '') + ' ' + item.page).toLocaleLowerCase().includes(wanted)) : []
      return <section className="combined-task-source" key={row.token} aria-label={'Favorites on ' + row.name}>
        <h3>{row.name}</h3>
        {!snapshot || snapshot.state !== 'online' ? <div className="combined-task-status" role="status">
          <span>{snapshot ? uiText(favoriteSourceStatus[snapshot.state]) : uiText('Loading…')}</span>
          {snapshot && <button onClick={() => void gateways.refresh(true)}>{uiText('Retry')}</button>}
        </div> : !items.length ? <p className="combined-task-status">{wanted ? uiText('No matching actions on this page.') : uiText('No favorites on this gateway')}</p>
          : <Section>{items.map(item => <Row key={item.ticket} icon={ExternalLink}
            action={() => gateways.show({ action: 'open', ticket: item.ticket })}
            detail={[item.type !== item.name && item.type, item.bot, item.page,
              item.elsewhere && uiText('Assigned to another gateway')].filter(Boolean).join(' · ')}>{item.name}</Row>)}</Section>}
      </section>
    })}
  </>
}
