import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import {
  ArrowLeft,
  ArrowUpRight,
  Check,
  ChevronDown,
  ChevronRight,
  Copy,
  Plus,
  RefreshCw,
} from 'lucide-react'
import type { AgentCopy, MarketAgent } from '../../electron/agentMarket'
import { openUpdate, useHermesUpdates } from '../hermesUpdates'
import { clearAgentLink, useLinkedAgent } from '../marketLinks'
import { returnToSearch, useSearchBack } from '../searchReturn'
import { handleIssue, suggestHandle } from '../shared/botHandle'
import { errorText, hash } from '../shared/identity'
import { uiText } from '../shared/localization'
import { fill } from '../shared/modelFallback'
import { readOnlyMessage } from '../shared/readOnly'
import { searchText } from '../shared/searchText'
import { loadRoster, modal, openBotInfo, openOutside, selectBot, startDraft, useHQ } from '../store'
import { AgentSearch } from './agent/Config'
import { PageActionField } from './PageActionField'
import { useFirstMatch } from './useFirstMatch'
import {
  anchor,
  Button,
  copy,
  Dialog,
  Feedback,
  Menu,
  type MenuPoint,
  Row,
  Section,
  Select,
  useResource,
} from './ui'
import './agentMarket.css'

const category = (value: string) => uiText(value.charAt(0).toUpperCase() + value.slice(1))
const words = (tools: string[]) => tools.map((tool) => tool.replaceAll('_', ' ')).join(' · ')

function Artwork({ agent, profile }: { agent: MarketAgent; profile: string }) {
  const element = useRef<HTMLSpanElement>(null)
  const [image, show] = useState('')
  useEffect(() => {
    if (!agent.artwork) return
    let active = true
    const observer = new IntersectionObserver(
      (entries) => {
        if (!entries.some((e) => e.isIntersecting)) return
        observer.disconnect()
        void window.hq
          .call('agentArtwork', { profile, id: agent.id })
          .then((src) => {
            if (active) show(src)
          })
          .catch(() => {})
      },
      { rootMargin: '160px' },
    )
    observer.observe(element.current!)
    return () => {
      active = false
      observer.disconnect()
    }
  }, [agent.id, agent.artwork, profile])
  const seed = hash(agent.id)
  const lift = seed % 47
  return (
    <span className="agent-print" ref={element} data-ink={seed % 5} aria-hidden="true">
      {!image && (
        <svg viewBox="0 0 360 180" preserveAspectRatio="xMidYMid slice">
          <circle cx={80 + (seed % 200)} cy={52 + lift} r={32 + lift / 2} fill="currentColor" opacity=".58" />
          {Array.from({ length: 17 }, (_, i) => (
            <path
              key={i}
              d={`M-10 ${72 + lift + i * 7} Q${75 + (seed % 45)} ${lift * 2 + i * 8} 186 ${110 - lift + i * 7} T390 ${44 + lift + i * 9}`}
              stroke="currentColor"
              strokeWidth={i / 8 + 1}
              fill="none"
            />
          ))}
        </svg>
      )}
      {image && <img src={image} alt="" onError={() => show('')} />}
    </span>
  )
}

function Credit({ agent }: { agent: MarketAgent }) {
  return (
    <span className="agent-credit">
      <span>{uiText(agent.tier)}</span>
      {agent.maintainer && ' · ' + agent.maintainer}
    </span>
  )
}

function AddedCopy({ profile, agent, item }: { profile: string; agent: MarketAgent; item: AgentCopy }) {
  const available = useHQ((s) => s.bots.some((b) => b.id === item.name && !b.hidden && !b.members))
  const setup = useResource(
    async () =>
      available && !item.recalled
        ? window.hq.call('marketAgentSetup', { profile, id: agent.id, name: item.name })
        : undefined,
    [profile, agent.id, item.name, available, item.recalled],
  )
  const [at, show] = useState<MenuPoint>()
  const readonly = useHQ((s) => s.host?.readOnly)
  const pending = setup.value?.pending ?? []
  const ready = !pending.length && !!setup.value
  return (
    <Row
      detail={
        <>
          {item.recalled ||
            (!available
              ? uiText('This copy is unavailable on this gateway.')
              : pending.length
                ? fill('Set up %@', pending.join(', '))
                : setup.error
                  ? uiText('Check required setup in Bot Info.')
                  : '')}
          {!!setup.value?.tools.length && (
            <span className="agent-tools">{fill('Current tools · %@', words(setup.value.tools))}</span>
          )}
        </>
      }
      right={
        available &&
        !item.recalled && (
          <div className="agent-buttons">
            {setup.error && (
              <Button plain icon={RefreshCw} label={uiText('Try again')} onClick={setup.reload} />
            )}
            <button
              className="secondary"
              onClick={() => {
                modal()
                openBotInfo(item.name)
              }}
            >
              {uiText('Bot Info')}
            </button>
            {ready && !readonly && item.starters.length > 0 && (
              <>
                <button
                  className="secondary"
                  aria-haspopup="menu"
                  aria-expanded={!!at}
                  aria-label={fill('Draft with @%@', item.name)}
                  onClick={(event) => show(at ? undefined : anchor(event, false, true))}
                >
                  {uiText('New draft')} <ChevronDown size={13} />
                </button>
                {at && (
                  <Menu
                    at={at}
                    close={() => show(undefined)}
                    items={item.starters.map((starter) => ({
                      label: starter.label,
                      detail: starter.prompt,
                      action: () => startDraft(item.name, starter.prompt),
                    }))}
                  />
                )}
              </>
            )}
            {ready && (
              <button
                className="primary"
                onClick={() => {
                  modal()
                  void selectBot(item.name)
                }}
              >
                {uiText('Open chat')}
              </button>
            )}
          </div>
        )
      }
    >
      @{item.name}
      {item.version && ' · v' + item.version}
    </Row>
  )
}

function serverNote(agent: MarketAgent) {
  return uiText(
    agent.bundled && agent.tier === 'Official'
      ? 'MCP servers for this bundled official agent start enabled.'
      : 'MCP servers start switched off.',
  )
}

function Requirement({ item }: { item: MarketAgent['needs'][number] }) {
  return (
    <Row
      detail={
        <>
          {item.description}
          {item.ref && <code>{item.ref}</code>}
          {item.command && <code>{item.command}</code>}
          {!!item.keys.length && <span className="agent-tools">{item.keys.join(', ')}</span>}
        </>
      }
    >
      {item.name} · {uiText(item.kind)} ·{' '}
      {uiText(item.required === null ? 'Requirement unknown' : item.required ? 'Required' : 'Optional')}
    </Row>
  )
}

function AgentReview({
  agent,
  profile,
  copies,
  cancel,
  done,
  tools,
  instructionsOnly,
}: {
  agent: MarketAgent
  profile: string
  copies: AgentCopy[]
  cancel: () => void
  tools?: string[]
  instructionsOnly: boolean
  done: (name: string, warnings?: boolean) => void
}) {
  const bots = useHQ((s) => s.bots)
  const gateway = useHQ((s) => s.host?.gatewayName) || uiText('Local Hermes')
  const readonly = useHQ((s) => s.host?.readOnly)
  const { id, version, sha } = agent
  // Only mounting the explicit instructions review can download SOUL.md.
  const instructions = useResource(
    async () =>
      instructionsOnly ? window.hq.call('reviewAgentInstructions', { profile, id, version }) : undefined,
    [instructionsOnly, profile, id, version],
  )
  const integrations = agent.needs.filter((item) => item.kind === 'MCP server' || item.kind === 'Plugin')
  const taken = [...bots.map((bot) => bot.id), ...copies.map((item) => item.name)]
  const [name, change] = useState(() =>
    handleIssue(agent.id, taken) ? suggestHandle(agent.title, taken) : agent.id,
  )
  const issue = handleIssue(name, taken)
  const [busy, wait] = useState(false)
  const [error, fail] = useState('')
  const disabled = busy || !!issue || readonly || (instructionsOnly && (!instructions.value || !!error))
  async function add() {
    if (disabled) return
    wait(true)
    fail('')
    try {
      if (instructionsOnly) {
        const result = await window.hq.call('addWithAgentInstructions', {
          profile,
          id,
          version,
          name,
          review: instructions.value!.review,
        })
        done(result.name, result.warnings)
      } else {
        const result = await window.hq.call('addMarketAgent', { profile, id, name, version, sha })
        done(result.name, result.warnings)
      }
      void loadRoster('poll')
    } catch (e) {
      fail(errorText(e))
      wait(false)
    }
  }
  return (
    <Dialog
      header
      label={uiText(instructionsOnly ? 'Add with instructions only' : 'Add agent')}
      className={instructionsOnly ? 'agent-instructions-review' : ''}
      onClose={() => {
        if (!busy) cancel()
      }}
    >
      <div className="dialog-body agent-review">
        <h3 tabIndex={-1} data-focus={instructionsOnly || undefined}>
          {agent.title} · v{agent.version}
        </h3>
        <p>
          {fill(
            instructionsOnly
              ? 'Create a separate Bot on %@ with these instructions and the gateway’s default tools. No playbooks, routines or connections are added.'
              : 'Create a separate Bot on %@. Your chats and keys stay where they are. Routines start paused.',
            gateway,
          )}
        </p>
        <p>
          {uiText(
            'A new Bot may have access to files, the terminal and the browser. Connect accounts and approve plugins separately.',
          )}
        </p>
        {instructionsOnly ? (
          <>
            <p>{uiText('Hermes may still use shared sign-ins on this gateway.')}</p>
            <Feedback {...instructions} />
            {instructions.value && (
              <div>
                <strong>{uiText('Instructions')}</strong>
                <pre className="agent-instructions">{instructions.value.soul}</pre>
              </div>
            )}
          </>
        ) : (
          <p>
            <strong>
              {uiText(tools?.length ? 'Tools a new Bot gets' : 'Tools requested by the author')}
            </strong>
            <span className="agent-tools">{words(tools?.length ? tools : agent.toolsets)}</span>
          </p>
        )}
        {!instructionsOnly && !!integrations.length && (
          <div>
            {integrations.some((item) => item.kind === 'MCP server') && <p>{serverNote(agent)}</p>}
            {integrations.map((item, i) => (
              <Requirement key={i} item={item} />
            ))}
          </div>
        )}
        <label>
          {uiText('Bot handle')}
          <input
            className="field"
            data-focus={!instructionsOnly || undefined}
            value={name}
            maxLength={64}
            autoComplete="off"
            spellCheck={false}
            disabled={busy}
            onChange={(e) => {
              change(e.target.value)
              if (!instructionsOnly) fail('')
            }}
          />
        </label>
        <Feedback loading={false} error={readonly ? readOnlyMessage : error || issue} />
        <div className="agent-buttons">
          <button className="secondary" onClick={cancel} disabled={busy}>
            {uiText('Cancel')}
          </button>
          <button className="primary" onClick={() => void add()} disabled={disabled}>
            {uiText(busy ? 'Adding…' : instructionsOnly ? 'Create Bot' : 'Add agent')}
          </button>
        </div>
      </div>
    </Dialog>
  )
}

function Details({
  agent,
  profile,
  copies,
  source,
  added,
}: {
  agent: MarketAgent
  profile: string
  copies: AgentCopy[]
  source?: 'gateway' | 'older'
  added: (item: AgentCopy) => void
}) {
  const [review, confirm] = useState<typeof source>()
  const [notice, say] = useState('')
  const installed = copies.filter((item) => item.id === agent.id)
  const recalled = installed.some((c) => c.recalled)
  const canAdd = source === 'gateway'
  const setup = useResource(
    async () =>
      canAdd && !recalled ? window.hq.call('marketAgentSetup', { profile, id: agent.id }) : undefined,
    [profile, agent.id, canAdd, recalled],
  )
  const tools = setup.value?.tools
  const allow = canAdd && !recalled && agent.reviewed
  const instructionsOnly = source === 'older' && !recalled && agent.pinnedInstructions
  useEffect(() => {
    if (review !== source) confirm(undefined)
  }, [source, review])
  const showSite = () => openOutside('https://hermesagent.com/marketplace/agents/' + agent.id)
  return (
    <article className="agent-details">
      <div className="agent-intro">
        <Artwork agent={agent} profile={profile} />
        <div>
          <Credit agent={agent} />
          <h2>{agent.title}</h2>
          <p>{agent.description}</p>
          <div className="agent-edition">
            {[
              category(agent.category),
              agent.version && 'v' + agent.version,
              agent.bundled && uiText('Ships with Hermes'),
            ]
              .filter(Boolean)
              .join(' · ')}
          </div>
          <div className="agent-buttons">
            {allow && (
              <button className="primary" onClick={() => confirm('gateway')}>
                <Plus size={15} />
                {uiText(installed.length ? 'Add another copy' : 'Review and add')}
              </button>
            )}
            {instructionsOnly && (
              <button className="primary" onClick={() => confirm('older')}>
                <Plus size={15} />
                {uiText('Add with instructions only')}
              </button>
            )}
            <button className="secondary" onClick={showSite}>
              {uiText('View on Hermes')} <ArrowUpRight size={14} />
            </button>
          </div>
          {source === 'older' && !instructionsOnly && !recalled && (
            <p className="hint">{uiText('HQ has no verified instructions for this release.')}</p>
          )}
          {canAdd && !agent.reviewed && (
            <p className="hint">{uiText('Hermes did not provide a complete listing for review.')}</p>
          )}
        </div>
      </div>
      {notice && (
        <p role="status" className="agent-notice">
          {notice}
        </p>
      )}
      {!!installed.length && (
        <Section title={uiText('Your Bots')}>
          {installed.map((item) => (
            <AddedCopy key={item.name} agent={agent} profile={profile} item={item} />
          ))}
        </Section>
      )}
      {(agent.job || agent.limits || agent.instructions) && (
        <Section title={uiText('What it does')}>
          {!!agent.job && <p>{agent.job}</p>}
          {!!agent.limits && <p>{agent.limits}</p>}
          {!!agent.instructions && <Row detail={agent.instructions}>{uiText('Instructions')}</Row>}
        </Section>
      )}
      {!!agent.starters.length && (
        <Section title={uiText('Conversation starters')}>
          {agent.starters.map((item, i) => (
            <Row
              key={i}
              detail={item.prompt}
              right={
                <Button
                  plain
                  icon={Copy}
                  label={fill('Copy %@', item.label)}
                  onClick={() => void copy(item.prompt)}
                />
              }
            >
              {item.label}
            </Row>
          ))}
        </Section>
      )}
      {!!agent.skills.length && (
        <Section title={uiText('Skills')}>
          {agent.skills.map((item, i) => (
            <Row key={i} detail={item.description}>
              {item.title}
            </Row>
          ))}
        </Section>
      )}
      {!!agent.routines.length && (
        <Section title={uiText('Routines · Start paused')}>
          {agent.routines.map((item, i) => (
            <Row
              key={i}
              detail={
                <>
                  {item.description}
                  <span className="agent-tools">
                    {[item.schedule, item.deliver].filter(Boolean).join(' · ')}
                  </span>
                </>
              }
            >
              {item.name}
            </Row>
          ))}
        </Section>
      )}
      <Section title={uiText('Tool access and setup')}>
        <Row detail={words(agent.toolsets) || uiText('Unknown')}>
          {uiText('Tools requested by the author')}
        </Row>
        {tools?.length ? (
          <Row detail={words(tools)}>{uiText('Tools a new Bot gets')}</Row>
        ) : (
          <p className="hint">
            {uiText(
              'A new Bot may have access to files, the terminal and the browser. Connect accounts and approve plugins separately.',
            )}
          </p>
        )}
        {agent.needs.some((item) => item.kind === 'MCP server') && <p>{serverNote(agent)}</p>}
        {agent.needs.map((item, i) => (
          <Requirement key={i} item={item} />
        ))}
        {agent.repo && <Row detail={agent.sha}>{agent.repo}</Row>}
        {agent.requiresHermes && <Row>{fill('Requires Hermes %@', agent.requiresHermes)}</Row>}
      </Section>
      {(allow || instructionsOnly) && review === source && (
        <AgentReview
          agent={agent}
          instructionsOnly={instructionsOnly}
          tools={tools}
          profile={profile}
          copies={copies}
          cancel={() => confirm(undefined)}
          done={(name, warnings) => {
            confirm(undefined)
            if (!instructionsOnly)
              added({ id: agent.id, name, version: agent.version, recalled: '', starters: agent.starters })
            say(
              fill(instructionsOnly ? 'Created @%@ with instructions only.' : 'Added @%@', name) +
                (warnings ? ' · ' + uiText('Hermes reported a warning. Check setup in Bot Info.') : ''),
            )
          }}
        />
      )}
    </article>
  )
}

export function AgentMarket({ profile }: { profile: string }) {
  const host = useHQ((s) => s.host)
  const online = useHQ((s) => s.status === 'online')
  const market = useResource(() => window.hq.call('agentMarket', { profile }), [profile, host?.gatewayId])
  const { own, shown, runs } = useHermesUpdates()
  const updating =
    own !== undefined && (shown === own || runs.some((run) => run.gateway === own && run.phase === 'working'))
  const checkOnReturn = useRef(false)
  const [query, type] = useState('')
  const [group, choose] = useState('')
  const [mine, filter] = useState(false)
  const [selected, pick] = useState('')
  const [newCopies, added] = useState<AgentCopy[]>([])
  const linked = useLinkedAgent()
  const fromSearch = useSearchBack()
  useEffect(() => clearAgentLink, [])
  const current = linked || selected
  const entries = market.value?.entries ?? []
  const copies = [...(market.value?.installed ?? []), ...newCopies]
  const selectedAgent = entries.find((agent) => agent.id === current)
  const scroll = useRef<HTMLDivElement>(null)
  const openFirst = useFirstMatch(scroll, current ? '' : query, '[data-agent]')
  const origin = useRef<{ top: number; id: string } | null>(null)
  const back = () => {
    pick('')
    clearAgentLink()
  }
  function focusHeader() {
    const dialog = scroll.current?.closest('dialog')
    dialog?.querySelector<HTMLElement>(current ? '[data-page-back]' : '.agent-filters-bar input')?.focus()
  }
  useLayoutEffect(() => {
    const area = scroll.current!
    if (current) {
      area.scrollTop = 0
      focusHeader()
    } else if (origin.current) {
      area.scrollTop = origin.current.top
      area.querySelector<HTMLElement>(`[data-agent="${origin.current.id}"]`)?.focus({ preventScroll: true })
      origin.current = null
    } else focusHeader()
  }, [current])
  // Escape steps back one level, while the dialog's close button always closes it.
  useEffect(() => {
    if (!current) return
    const dialog = scroll.current?.closest('dialog')
    const escape = (event: KeyboardEvent) => {
      if (
        event.key !== 'Escape' ||
        event.defaultPrevented ||
        event.isComposing ||
        (event.target instanceof Element && event.target.closest('[role="menu"]'))
      )
        return
      event.preventDefault()
      event.stopPropagation()
      back()
    }
    dialog?.addEventListener('keydown', escape)
    return () => dialog?.removeEventListener('keydown', escape)
  }, [current])
  const source = market.value?.source
  const writable = !!host && !host.engine && !host.readOnly && online
  useEffect(() => {
    // Re-read the catalog after the update sheet closes, including a hidden update
    // that finishes later. Never retry a creation or start an install on return.
    if (source === 'older' && updating) checkOnReturn.current = true
    if (checkOnReturn.current && !updating && writable) {
      checkOnReturn.current = false
      market.reload()
    }
  }, [source, updating, writable, market.reload])
  const message = host?.readOnly
    ? readOnlyMessage
    : !online
      ? 'Reconnect to your gateway to add agents.'
      : source === 'offline'
        ? 'Showing the public catalog. Reconnect to Hermes to add agents.'
        : ''
  const terms = searchText(query.trim()).split(/\s+/)
  const matches = entries
    .filter((agent) => {
      const own = copies.filter((item) => item.id === agent.id)
      if ((mine && source === 'gateway' && !own.length) || (group && group !== agent.category)) return false
      const text = searchText(
        [
          agent.title,
          agent.id,
          agent.description,
          agent.job,
          agent.maintainer,
          agent.tier,
          category(agent.category),
          agent.category,
          ...agent.toolsets,
          ...agent.tags,
          ...own.map((c) => c.name),
          ...agent.skills.map((s) => s.title),
          ...agent.needs.map((n) => n.name),
        ].join(' '),
      )
      return terms.every((term) => text.includes(term))
    })
    .sort((a, b) => (a.featured || Infinity) - (b.featured || Infinity) || a.title.localeCompare(b.title))
  const categories = [...new Set(entries.map((agent) => agent.category))].sort()
  function refresh() {
    setTop()
    added([])
    market.reload()
  }
  function setTop() {
    if (scroll.current) scroll.current.scrollTop = 0
  }
  function search(value: string) {
    setTop()
    type(value)
  }
  return (
    <Dialog className="agent-market" label={uiText('Agents')} onClose={() => modal()}>
      <header className="agent-bar">
        {(current || fromSearch) && (
          <Button
            data-page-back
            plain
            icon={ArrowLeft}
            label={uiText(current ? 'Back to Agents' : 'Back to search')}
            onClick={current ? back : returnToSearch}
          />
        )}
        <h2>{uiText('Agents')}</h2>
        <span>
          {host?.gatewayName || uiText('Local Hermes')} · @{profile}
        </span>
        {current && (source !== 'gateway' || !selectedAgent?.reviewed) && (
          <Button
            plain
            icon={RefreshCw}
            label={uiText('Refresh agents')}
            disabled={market.loading}
            onClick={refresh}
          />
        )}
      </header>
      {!current && (
        <div className="agent-filters-bar">
          <AgentSearch
            label={uiText('Search agents, tools and authors')}
            value={query}
            change={search}
            submit={openFirst}
          />
          <Select
            label={uiText('Agent category')}
            value={group}
            change={(value) => {
              setTop()
              choose(value)
            }}
            options={[
              ['', uiText('All categories')],
              ...categories.map((key): [string, string] => [key, category(key)]),
            ]}
          />
          {source === 'gateway' && (
            <button
              className="secondary"
              aria-pressed={mine}
              onClick={() => {
                setTop()
                filter(!mine)
              }}
            >
              {mine && <Check size={14} />}
              {uiText('Added')}
            </button>
          )}
          <Button
            plain
            icon={RefreshCw}
            label={uiText('Refresh agents')}
            disabled={market.loading}
            onClick={refresh}
          />
        </div>
      )}
      <div className="dialog-body gateway-tools" ref={scroll}>
        {message && <p className="agent-notice">{uiText(message)}</p>}
        {writable && source === 'older' && own !== undefined && (
          <div className="agent-notice agent-update">
            <span>{uiText('Update Hermes to add agents with their full set of tools and playbooks.')}</span>
            <button
              className="primary"
              onClick={() => {
                // The update button can disappear when the sheet returns to a newer catalog.
                focusHeader()
                void openUpdate(own)
              }}
            >
              {uiText('Update Hermes')}
            </button>
          </div>
        )}
        <Feedback {...market} reload={refresh} />
        {market.value &&
          (current ? (
            selectedAgent ? (
              <Details
                key={current}
                profile={profile}
                agent={selectedAgent}
                copies={copies}
                source={writable && !updating && source !== 'offline' ? source : undefined}
                added={(item) => added((old) => [...old, item])}
              />
            ) : (
              <p className="agent-notice" role="status">
                {uiText('This agent is no longer in the catalog.')}
              </p>
            )
          ) : (
            <>
              {copies
                .filter((c) => c.recalled && !entries.some((agent) => agent.id === c.id))
                .map((c) => (
                  <p className="agent-notice" role="alert" key={c.name}>
                    @{c.name} · {uiText('Removed from the catalog')} · {c.recalled}
                  </p>
                ))}
              {!matches.length && (
                <div className="agent-empty">
                  <h3>
                    {uiText(
                      !entries.length
                        ? 'No agents available'
                        : mine && !copies.length
                          ? 'No agents added yet'
                          : 'No matching agents',
                    )}
                  </h3>
                  {(query || group || mine) && (
                    <button
                      className="secondary"
                      onClick={() => {
                        type('')
                        choose('')
                        filter(false)
                      }}
                    >
                      {uiText('Clear filters')}
                    </button>
                  )}
                </div>
              )}
              <div className="agent-shelf">
                {matches.map((agent) => (
                  <button
                    key={agent.id}
                    data-agent={agent.id}
                    onClick={() => {
                      origin.current = { top: scroll.current!.scrollTop, id: agent.id }
                      pick(agent.id)
                    }}
                  >
                    <Artwork agent={agent} profile={profile} />
                    <span className="agent-summary">
                      <span className="agent-topic">
                        {category(agent.category)}
                        {copies.some((c) => c.id === agent.id) && (
                          <span>
                            <Check size={13} />
                            {uiText('Added')}
                          </span>
                        )}
                      </span>
                      <strong>{agent.title}</strong>
                      <span className="agent-blurb">{agent.description}</span>
                      <span className="agent-signature">
                        <Credit agent={agent} />
                        <ChevronRight size={15} />
                      </span>
                    </span>
                  </button>
                ))}
              </div>
            </>
          ))}
      </div>
      {!current && <PageActionField page="market-agents" query={query} search={search} first={openFirst} />}
    </Dialog>
  )
}
