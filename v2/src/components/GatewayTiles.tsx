import { uiText } from '../shared/localization'
import { FileText, Image as Picture, LayoutDashboard, Link } from 'lucide-react'
import { tileSourceStatus, type CombinedTileRequest, type PageSourceRow, type TileSourceSnapshot } from '../shared/combinedPages'
import { errorText } from '../shared/identity'
import { Row, Section } from './ui'
import type { useGatewayPage } from './gatewayPage'

export const askTiles = (request: CombinedTileRequest) => window.hq.call('combinedTiles', request)
const icons = { file: LayoutDashboard, image: Picture, link: Link }
const kinds = { file: 'Page', image: 'Image', link: 'Web link' }
export const onlineTileSources = (page: Pick<ReturnType<typeof useGatewayPage<TileSourceSnapshot>>, 'sources' | 'snapshots'>): PageSourceRow[] =>
  (page.sources ?? []).filter(source => page.snapshots[source.token]?.state === 'online')

/**
 * The other gateways' pinned tiles under this window's own board, in a window
 * showing All Gateways. Cards carry a name, a kind, a Bot and a page, never a
 * tile's content. A tile opens in its own gateway's window, which alone may
 * approve, show, edit, update or restore it.
 */
export function GatewayTiles({ page, term, local }: {
  page: ReturnType<typeof useGatewayPage<TileSourceSnapshot>>
  term: string
  /** This window's own board: how many tiles it has in all and shows now. */
  local: { answered: boolean; count: number; shown: number }
}) {
  const { sources, snapshots, reading, error, fail, refresh } = page
  const sections = (sources ?? []).map(source => {
    const snapshot = snapshots[source.token] as TileSourceSnapshot | undefined
    const all = snapshot?.state === 'online' ? snapshot.tiles : []
    const rows = all.filter(row => !term || [row.name, row.bot, row.page, source.name].join(' ').toLocaleLowerCase().includes(term))
    return { source, snapshot, all, rows }
  })
  const answered = local.answered && !!sources && sections.every(section => section.snapshot?.state === 'online')
  const total = local.count + sections.reduce((sum, section) => sum + section.all.length, 0)
  const shown = local.shown + sections.reduce((sum, section) => sum + section.rows.length, 0)
  return <div className="gateway-tiles">
    {error && <p className="gateway-tiles-note" role="alert">{uiText(error)}</p>}
    {sections.map(({ source, snapshot, all, rows }) => {
      // While searching, a gateway with tiles but no match says nothing of its own.
      if (snapshot?.state === 'online' && all.length > 0 && !rows.length) return null
      return <section key={source.token} aria-label={uiText("Tiles on %@").replace('%@', () => source.name)}>
        <Section title={source.name}>
          {!snapshot || snapshot.state !== 'online' ? <Row right={snapshot?.state === 'closed'
            ? <button className="secondary" onClick={() => void window.hq.call('gatewayUse', { id: source.id }).catch(error => fail(errorText(error)))}>{uiText("Open window")}</button>
            : snapshot && !['sleeping', 'unsupported'].includes(snapshot.state)
              ? <button className="secondary" disabled={!!reading[source.token]} onClick={() => void refresh(false)}>{uiText("Retry")}</button>
              : undefined}>
            <span role="status">{snapshot ? uiText(tileSourceStatus[snapshot.state]) : uiText("Loading tiles…")}</span>
          </Row> : <>
            {rows.map(row => {
              const Icon = icons[row.kind] ?? FileText
              return <Row key={row.ticket} leading={<Icon size={18} aria-hidden="true" />}
                label={uiText("Open %@ in its gateway window").replace('%@', () => row.name + ' · ' + source.name)}
                detail={[uiText(kinds[row.kind] ?? 'Page'), row.bot, row.page].join(' · ')}
                action={() => {
                  fail('')
                  void askTiles({ action: 'open', ticket: row.ticket }).catch(error => { fail(errorText(error)); void refresh(false) })
                }}>{row.name}</Row>
            })}
            {!all.length && <Row><span role="status">{uiText("No tiles on this gateway")}</span></Row>}
          </>}
        </Section>
      </section>
    })}
    {answered && total === 0 && <p className="gateway-tiles-note" role="status">{uiText("No tiles")}</p>}
    {total > 0 && shown === 0 && !!term && <p className="gateway-tiles-note" role="status">{uiText("No matching tiles")}</p>}
  </div>
}
