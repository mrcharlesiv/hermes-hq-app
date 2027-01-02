import { uiText } from '../../shared/localization'
import { fillWords } from '../../shared/clawWords'
import { allowance } from '../../shared/allowance'
import { useUsageDirection } from '../useUsage'
import { isClawTool } from '../../shared/clawTools'
import { ClawUsageReport } from './ClawUsageReport'
import { ClawPanelView } from './ClawPanelView'
import type { FeatureProps } from './AgentHub'
import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { useHQ } from '../../store'
import { canOpenAgent, canReadClawSection, isHQ } from '../../shared/availability'
import {
  sessionWorkspaceKey,
  clawSections,
  relatedClawTools,
  clawCategories,
  clawGroups,
  coveredView,
  clawTitle,
  clawWorkSection,
  type ClawSection,
} from '../../shared/clawSections'
import { RefreshCw } from 'lucide-react'
import { ClawHead, ClawNoMatches, ClawUnavailable } from './ClawHead'
import { Button, Feedback, Row, Section, Select, useResource } from '../ui'

const emptyView = {
  devices: 'No paired devices.',
  nodes: 'No connected nodes.',
  usage: 'No provider limits reported.',
  logs: 'No log entries yet',
  models: 'No models are available on this gateway.',
  voice: 'No speech settings reported.',
  skills: 'No skills listed for this agent.',
  plugins: 'No installed plugins.',
  channels: 'No channel accounts listed.',
  memory: 'No matching memories. Try another word or phrase.',
  dreams: 'No dream diary entries yet.',
  board: 'No Workboard cards yet.',
  files: 'No agent files',
  jobs: 'No scheduled jobs yet.',
}

export function ClawSections({
  profile,
  initial,
  work = false,
  pickerTarget,
  protect,
  go,
}: {
  profile: string
  initial?: string
  // In the main window, beside the chat. Setting up an agent or the gateway stays in Settings.
  work?: boolean
  pickerTarget?: HTMLSpanElement | null
  protect: FeatureProps['protect']
  go: FeatureProps['go']
}) {
  const host = useHQ((s) => s.host)
  const available = (key: string) => canOpenAgent(host, 'system', key)
  const allowed = (Object.keys(clawSections) as ClawSection[]).filter(available)
  const fallback: ClawSection = allowed.includes('status') ? 'status' : (allowed[0] ?? 'status')
  const [editing, lock] = useState(false)
  const requestedKey = sessionWorkspaceKey(initial)
  const requestedSection = requestedKey
    ? 'sessionWorkspace'
    : initial && Object.hasOwn(clawSections, initial)
      ? (initial as ClawSection)
      : undefined
  const initialSection = requestedSection && available(requestedSection) ? requestedSection : fallback
  const [targetKey, target] = useState(() =>
    initialSection === 'sessionWorkspace' ? requestedKey : undefined,
  )
  const [section, pick] = useState<ClawSection>(initialSection)
  const [text, type] = useState('')
  const [query, search] = useState<string>()
  // Settings owns the open page, so its title, sidebar and Back button follow the View list.
  const [shown, show] = useState(initial)
  if (shown !== initial) {
    show(initial)
    if (initialSection !== section) lock(false)
    type('')
    search(undefined)
    target(initialSection === 'sessionWorkspace' ? requestedKey : undefined)
    pick(initialSection)
  }
  const allowedSection = available(section)
  const activeSection = allowedSection ? section : fallback
  const activeTargetKey = allowedSection && activeSection === 'sessionWorkspace' ? targetKey : undefined
  const memory = activeSection === 'memory'
  const readable = canReadClawSection(host, activeSection)
  const fileAccess = host?.clawCatalogs?.agentFileContents !== false
  const canQuery = readable && (activeSection !== 'files' || fileAccess)
  const activeQuery = allowedSection && canQuery ? query : undefined
  const input = useRef<HTMLInputElement>(null)
  useLayoutEffect(() => {
    // Dialog handles direct entry via data-focus. The picker changes the page
    // inside an already open dialog.
    if (memory) input.current?.focus()
  }, [memory, readable])
  const listed = (key: ClawSection) => available(key) && !coveredView(key, available)
  useEffect(() => {
    if (allowedSection && allowed.length) {
      if (!canQuery) search(undefined)
      return
    }
    type('')
    search(undefined)
    target(undefined)
    lock(false)
    if (allowed.length && section !== fallback) pick(fallback)
  }, [allowedSection, allowed.length, fallback, section, canQuery])
  const response = useResource(
    async () =>
      !allowed.length || !readable || isClawTool(activeSection) || (memory && !activeQuery)
        ? undefined
        : window.hq.call('clawRead', { profile, section: activeSection, query: activeQuery }),
    [profile, activeSection, activeQuery, allowed.length, readable],
  )
  const filter = memory ? '' : text.toLowerCase().trim()
  const direction = useUsageDirection()
  const rows = response.value?.map(r => !r.allowances ? r : {
    ...r, detail: [r.detail, ...r.allowances.map(w =>
      [w.label, allowance(w.left, Number.isInteger(w.left) ? 0 : 1, direction).text].filter(Boolean).join(' · '),
    )].filter(Boolean).join(' · '),
  }).filter(
    (r) => !filter || (r.name + ' ' + r.detail).toLowerCase().includes(filter),
  )
  const choose = (s: ClawSection) => {
    if (work && !clawWorkSection(s)) return go('system', s)
    type('')
    search(undefined)
    target(undefined)
    pick(s)
    go('system', s)
  }
  const place = (key: ClawSection) => !work || !!clawWorkSection(key)
  const select = (
    <Select
      label={uiText(isHQ(host) ? "View" : "OpenClaw section")}
      iconOnly={!!pickerTarget}
      value={activeSection}
      options={Object.entries(clawSections)
        .filter(([key]) => (listed(key as ClawSection) && place(key as ClawSection)) || key === activeSection)
        .map(([key, name]): [string, string] => [key, uiText(work ? clawTitle(key as ClawSection) : name)])}
      group={(id) => uiText(clawCategories[id as ClawSection])}
      disabled={editing}
      change={(v) => choose(v as ClawSection)}
    />
  )
  const picker = pickerTarget ? createPortal(select, pickerTarget) : select
  if (!allowed.length)
    return (
      <Section>
        <Row>{uiText(isHQ(host) ? "Connecting…" : "No OpenClaw sections are available on this connection.")}</Row>
      </Section>
    )
  const links = relatedClawTools[activeSection]?.filter(available)
  const related = !!links?.length && (
    <Section>
      {links.map((key) => (
        <Row key={key} action={() => choose(key)}>{uiText(clawSections[key])}</Row>
      ))}
    </Section>
  )
  if (!readable)
    return (
      <>
        <ClawHead section={activeSection} picker={picker} />
        <ClawUnavailable key={activeSection} title={memory
          ? uiText('Memory search isn’t available on this connection.')
          : fillWords(uiText('This connection can’t show %@.'), [uiText(clawSections[activeSection])])} />
        {related}
      </>
    )
  if (isClawTool(activeSection))
    return (
      <>
        {activeSection === 'usageReport' ? (
          <>
            <ClawHead section={activeSection} picker={picker} />
            <ClawUsageReport profile={profile} />
          </>
        ) : (
          <ClawPanelView
            key={profile + ':' + activeSection}
            profile={profile}
            section={activeSection}
            sessionKey={activeTargetKey}
            lock={lock}
            go={(next) => available(next) && choose(next)}
            protect={protect}
            picker={picker}
          />
        )}
        {activeSection === 'status' && (
          <fieldset className="claw-directory" disabled={editing} aria-label={uiText('All pages')}>
            {clawGroups
              .map((group) => ({
                group,
                keys: allowed.filter((key) => key !== 'status' && clawCategories[key] === group && listed(key)),
              }))
              .filter(({ keys }) => keys.length)
              .map(({ group, keys }) => (
                <Section key={group} title={group}>
                  {keys.map((key) => (
                    <Row key={key} action={() => choose(key)}>
                      {clawSections[key]}
                    </Row>
                  ))}
                </Section>
              ))}
          </fieldset>
        )}
      </>
    )
  return (
    <>
      <ClawHead section={activeSection} picker={picker}>
        {(!memory || activeQuery) && (
          <Button plain icon={RefreshCw} size={15} label={uiText("Refresh")} onClick={response.reload} disabled={response.loading} />
        )}
      </ClawHead>
      {memory ? (
        <form
          className="claw-search"
          role="search"
          onSubmit={(e) => {
            e.preventDefault()
            const next = text.trim()
            if (!next || response.loading) return
            if (activeQuery === next) response.reload()
            else search(next)
          }}
        >
          <input
            ref={input}
            data-focus
            className="field"
            role="searchbox"
            aria-label={uiText('Search memory')}
            placeholder={uiText('A word or phrase')}
            value={text}
            maxLength={500}
            onChange={(e) => type(e.target.value)}
          />
          <button className="primary" disabled={!text.trim() || response.loading}>
            {uiText('Search')}
          </button>
        </form>
      ) : activeSection === 'files' && activeQuery ? (
        <Section>
          <Row
            action={() => {
              search(undefined)
              type('')
            }}
          >
            {uiText('Back to agent files')}
          </Row>
        </Section>
      ) : !!response.value?.length && (
        <label className="search-field">
          {uiText('Filter results')}
          <input ref={input} type="search" value={text} maxLength={500} onChange={(e) => type(e.target.value)} />
        </label>
      )}
      {(!memory || activeQuery) && <Section title={memory && activeQuery
        ? fillWords(uiText('Results for “%@”'), [activeQuery]) : undefined}>
        <Feedback {...response} />
        {rows?.length === 0 && (filter && response.value?.length
          ? <ClawNoMatches clear={() => { type(''); input.current?.focus() }} />
          : <Row><span role="status">{uiText(emptyView[activeSection])}</span></Row>)}
        {rows?.map((r, i) =>
          activeSection === 'dreams' || (activeSection === 'files' && activeQuery) ? (
            <pre key={i} style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
              {r.detail}
            </pre>
          ) : (
            <Row
              key={i}
              detail={r.detail}
              action={
                r.file && fileAccess
                  ? () => {
                      type('')
                      search(r.file)
                    }
                  : undefined
              }
            >
              {r.name || 'Record'}
            </Row>
          ),
        )}
      </Section>}
      {related}
    </>
  )
}
