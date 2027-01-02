import { uiText } from '../shared/localization'
import { useEffect, useMemo, useRef, useState } from 'react'
import { projectSourceStatus, type CombinedProjectRequest, type ProjectSourceSnapshot } from '../shared/combinedPages'
import { errorText } from '../shared/identity'
import { ProjectLook } from './SessionMarks'
import { Row, Section } from './ui'
import { useGatewayPage } from './gatewayPage'

const ask = (request: CombinedProjectRequest) => window.hq.call('combinedProjects', request)

/**
 * The other gateways' projects under this window's own list, in a window showing
 * All Gateways. Rows are for reading; a project opens in its own gateway's window.
 */
export function GatewayProjects({ term, reload, local }: {
  term: string
  /** Changes when the person presses Refresh on the page. */
  reload: number
  /** This window's own list: whether it answered, and how many projects it has and shows. */
  local: { answered: boolean; count: number; shown: number }
}) {
  const { sources, snapshots, reading, error, fail, refresh } = useGatewayPage<ProjectSourceSnapshot>('projects', ask)
  const [opening, setOpening] = useState('')
  const first = useRef(reload)
  useEffect(() => {
    if (first.current === reload) return
    first.current = reload
    void refresh(true, true)
  }, [reload, refresh])
  const sections = useMemo(() => (sources ?? []).map(source => {
    const snapshot = snapshots[source.token] as ProjectSourceSnapshot | undefined
    const all = snapshot?.state === 'online' ? snapshot.projects : []
    const rows = all.filter(row => !term || [row.name, row.description, ...row.bots, source.name]
      .some(text => text?.toLowerCase().includes(term)))
    return { source, snapshot, all, rows }
  }), [sources, snapshots, term])
  const answered = local.answered && !!sources && sections.every(section => section.snapshot?.state === 'online')
  const total = local.count + sections.reduce((sum, section) => sum + section.all.length, 0)
  const shown = local.shown + sections.reduce((sum, section) => sum + section.rows.length, 0)
  return <>
    {error && <p className="session-index-note" role="alert">{uiText(error)}</p>}
    {sections.map(({ source, snapshot, all, rows }) => {
      // While searching, a gateway with projects but no match says nothing of its own.
      if (snapshot?.state === 'online' && all.length > 0 && !rows.length) return null
      const label = uiText("Projects on %@").replace('%@', () => source.name)
      return <section key={source.token} aria-label={label} className="gateway-projects">
        <Section className="project-directory" title={source.name}>
          {!snapshot || snapshot.state !== 'online' ? <Row right={snapshot?.state === 'closed'
            ? <button className="secondary" onClick={() => void window.hq.call('gatewayUse', { id: source.id }).catch(error => fail(errorText(error)))}>{uiText("Open window")}</button>
            : snapshot && !['sleeping', 'unsupported'].includes(snapshot.state)
              ? <button className="secondary" disabled={!!reading[source.token]} onClick={() => void refresh(false)}>{uiText("Retry")}</button>
              : undefined}>
            <span role="status">{snapshot ? uiText(projectSourceStatus[snapshot.state]) : uiText("Loading projects…")}</span>
          </Row> : <>
            {rows.map(row => <div className="session-pair" key={row.ticket}>
              <Row leading={<ProjectLook id="" />} label={uiText("Open %@ in its gateway window").replace('%@', () => row.name + ' · ' + source.name)}
                detail={[row.bots.join(', '), row.description].filter(Boolean).join(' · ')}
                action={() => {
                  if (opening) return
                  setOpening(row.ticket); fail('')
                  void ask({ action: 'open', ticket: row.ticket })
                    .catch(error => { fail(errorText(error)); void refresh(false) })
                    .finally(() => setOpening(''))
                }}>{row.name}</Row>
            </div>)}
            {!all.length && <Row><span role="status">{uiText("No projects on this gateway")}</span></Row>}
            {!!snapshot.failed.length && <Row><span role="status">{uiText("Could not load projects for %@.").replace('%@', () => snapshot.failed.join(', '))}</span></Row>}
          </>}
        </Section>
      </section>
    })}
    {answered && total === 0 && <p className="session-index-note" role="status">{uiText("No projects")}</p>}
    {total > 0 && shown === 0 && !!term && <p className="session-index-note" role="status">{uiText("No matching projects.")}</p>}
  </>
}
