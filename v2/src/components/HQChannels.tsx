import { useImperativeHandle, useState, type Ref } from 'react'
import { RefreshCw } from 'lucide-react'
import { afterFailedEnable, channelDraftChanged, channelEnableFields, channelNames, emptyChannelDraft, type Channel,
  type ChannelChange } from '../shared/hqChannels'
import { uiText } from '../shared/localization'
import { errorText } from '../shared/identity'
import { errorWords } from '../shared/errorWords'
import type { Bot } from '../shared/types'
import { Brand } from './Brand'
import { DiscardChanges } from './DiscardChanges'
import { Button, Feedback, Row, Section, Spinner, Toggle, useResource } from './ui'

export function channelMatches(query: string) {
  const needle = query.toLowerCase().trim()
  return (Object.keys(channelNames) as Channel[]).filter(id =>
    [channelNames[id], 'Messaging', uiText('Messaging')].some(label => label.toLowerCase().includes(needle)))
}
const load = async () => (await window.hq.call('hqHost', { action: 'channelStatus' })).channels
const states = { starting: 'Connecting…', listening: 'Listening for messages', retrying: 'Reconnecting…', paused: 'Paused' }
const instructions = {
  slack: 'Turn on Socket Mode and subscribe to message.im or the message events for your channel. Use an app token with connections:write.',
  telegram: 'Create a dedicated bot with BotFather. Remove any webhook and stop other polling clients.',
  discord: 'Invite your bot with permission to view and send messages and read history. Enable Message Content Intent.',
  whatsapp: 'Forward HTTPS to http://127.0.0.1:18936/whatsapp on the computer running HQ. Subscribe to messages in Meta after enabling replies.',
}
export function ChannelCards({ query, agentId, open }: { query: string; agentId: string; open(provider: Channel): void }) {
  const status = useResource(load, [agentId])
  const matches = channelMatches(query)
  if (!matches.length) return null
  return (
    <section data-apps="messaging">
      <h3 className="apps-heading">{uiText('Messaging')}</h3>
      <p className="apps-note">{uiText('Connect directly with a dedicated account. No Composio key needed.')}</p>
      <div className="app-grid">
        {matches.map(provider => {
          const route = status.value?.routes.find(r => r.agentId === agentId && r.provider === provider)
          return (
            <div className="app-cell" key={provider}>
              <button className="app-name" data-app={'messaging-' + provider} onClick={() => open(provider)}>
                <Brand slug={provider} />
                <span>
                  <strong>{channelNames[provider]}</strong>
                  <small>{uiText(route ? states[route.state] : 'Set up automatic replies')}</small>
                </span>
              </button>
            </div>
          )
        })}
      </div>
    </section>
  )
}

/** Ask the setup page before leaving it. It runs `go` once nothing typed would be lost by surprise. */
export type ChannelLeave = { leave(go: () => void): void }

export function ChannelSetup({ bot, provider, locked, ref }: { bot: Bot; provider: Channel; locked: boolean; ref?: Ref<ChannelLeave> }) {
  const result = useResource(load, [bot.id], true)
  const [draft, edit] = useState(emptyChannelDraft)
  const { fields, oauth, started } = draft
  const [leaving, leave] = useState<() => void>()
  const [signInAgain, askAgain] = useState(false)
  const [busy, wait] = useState(false)
  const [error, fail] = useState('')
  const [confirm, ask] = useState(false)
  const status = result.value
  const route = status?.routes.find(r => r.provider === provider && r.agentId === bot.id)
  const eligible = status?.bots.some(b => b.id === bot.id && b.eligible)
  const unsaved = !!status && !route && channelDraftChanged(draft)
  useImperativeHandle(ref, () => ({
    leave(go) {
      if (busy) return
      if (unsaved) leave(() => go)
      else go()
    },
  }), [busy, unsaved])
  const disabled = busy || result.loading || locked
  const field = (name: string, label: string, secure = true) => (
    <label className="channel-field">
      {uiText(label)}
      <input className="field" type={secure ? 'password' : 'text'} autoComplete={secure ? 'new-password' : 'off'}
        autoCapitalize="none" spellCheck={false} disabled={disabled} value={fields[name] ?? ''}
        onChange={e => { const { value } = e.target
          edit(old => ({ ...old, fields: { ...old.fields, [name]: value } })); fail('') }} />
    </label>
  )
  const submit = async (action: ChannelChange['action']) => {
    if (!status || disabled) return
    const base = { revision: status.revision, confirm: true, agentId: bot.id } as const
    const room = fields.room?.trim() ?? '', senders = fields.senders?.trim() ?? ''
    const change: ChannelChange = action === 'remove' ? { ...base, provider, action }
      : action === 'install' ? { ...base, provider: 'slack', action, clientId: fields.clientId, redirect: fields.redirect, room, senders }
      : { ...base, provider, action, ...channelEnableFields(draft, provider) }
    const failed = (signInValid: boolean) => {
      if (action !== 'enable' || !oauth) return
      edit(old => afterFailedEnable(old, signInValid))
      askAgain(!signInValid)
    }
    wait(true)
    fail('')
    try {
      const { channels, channelProblem } = await window.hq.call('hqHost', { action: 'channelChange', change })
      if (channelProblem) {
        fail(errorWords(channelProblem.message))
        failed(channelProblem.signInValid)
      } else if (channels?.url) {
        await window.hq.call('external', { url: channels.url })
        edit(old => ({ ...old, started: true }))
        askAgain(false)
      } else {
        edit(emptyChannelDraft)
        ask(false)
        result.reloadWith(channels)
      }
    } catch (e) {
      fail(errorWords(errorText(e)))
      // Nothing says the sign-in survived, so it is not offered again.
      failed(false)
    } finally { wait(false) }
  }
  return (
    <div className="app-detail dialog-body">
      <div className="app-hero">
        <Brand slug={provider} />
        <h2>{channelNames[provider]} · {bot.name}</h2>
        <p>{uiText(instructions[provider])}</p>
        <Button plain icon={RefreshCw} label={uiText('Refresh')} disabled={busy} onClick={result.reload} />
      </div>
      {!status ? <Feedback {...result} /> : route ? (
        <Section title={uiText('Automatic replies')}>
          <Row detail={route.senders.join(', ')}>{uiText('Allowed sender IDs')}</Row>
          <Row detail={route.room || uiText('Direct messages only')}>{uiText('Conversation')}</Row>
          <Row detail={route.failed ? uiText('A reply failed. Check permissions and refresh.') : undefined}>
            {uiText(states[route.state])}
          </Row>
          <div className="connect-confirm">
            {confirm ? (
              <>
                <p>{uiText('Stop replies and remove these credentials from HQ?')}</p>
                <button className="secondary" disabled={busy} onClick={() => ask(false)}>{uiText('Cancel')}</button>{' '}
                <button className="secondary danger" disabled={disabled} onClick={() => void submit('remove')}>{uiText('Disconnect')}</button>
              </>
            ) : <button className="secondary danger" disabled={disabled} onClick={() => ask(true)}>{uiText('Disconnect')}</button>}
          </div>
        </Section>
      ) : !eligible ? <p>{uiText('Choose a Bot with Ask first access.')}</p> : (
        <div className="connect-steps">
          <p>{uiText('Use only trusted sender IDs, separated by commas. They can ask this Bot to use its files and tools. Replies go back automatically while HQ is running.')}</p>
          {field('senders', provider === 'whatsapp' ? 'Allowed phone numbers with country code, digits only' : 'Allowed sender IDs', false)}
          {provider !== 'whatsapp' && field('room', 'Group or channel ID, blank for direct messages only', false)}
          {fields.room?.trim() && <p>{uiText('Everyone in this conversation can see replies.')}</p>}
          {provider === 'slack' && (
            <>
              <Row right={<Toggle label={uiText('Install with Slack')} on={oauth} disabled={disabled}
                change={on => { edit(old => ({ ...old, oauth: on })); fail('') }} />}>
                {uiText('Install with Slack')}
              </Row>
              {oauth && <>
                <p>{uiText('Use your Slack app’s registered HTTPS redirect. After installing, paste the full returned URL here within 10 minutes.')}</p>
                {field('clientId', 'Slack client ID', false)}
                {field('redirect', 'Registered HTTPS redirect URL', false)}
                <button className="secondary" disabled={disabled || !fields.senders?.trim()} onClick={() => void submit('install')}>{uiText('Open Slack')}</button>
                {signInAgain && <p role="status">{uiText('Choose Open Slack to sign in again. Your other details are still here.')}</p>}
                {started && <>{field('callback', 'Returned URL')}{field('clientSecret', 'Slack client secret')}</>}
              </>}
              {field('appToken', 'Socket Mode app token')}
            </>
          )}
          {!oauth && field('token', provider === 'whatsapp' ? 'Cloud API access token' : 'Bot token')}
          {provider === 'whatsapp' && <>
            {field('phoneId', 'Business phone number ID', false)}
            {field('appSecret', 'Meta app secret')}
            {field('verifyToken', 'Webhook verification token (16–128 letters, digits, - or _)')}
          </>}
          <p>{uiText('Credentials stay encrypted on the computer running HQ.')}</p>
          <button className="primary" disabled={disabled || (oauth && !(started && fields.callback?.trim() && fields.clientSecret?.trim())) || !fields.senders?.trim()}
            onClick={() => void submit('enable')}>{uiText('Enable automatic replies')}</button>
        </div>
      )}
      {busy && <Spinner />}
      {error && <p role="alert" className="danger">{error}</p>}
      {status && result.error && <Feedback {...result} />}
      {leaving && <DiscardChanges name={channelNames[provider] + ' · ' + bot.name} keep={() => leave(undefined)}
        discard={() => { edit(emptyChannelDraft); leave(undefined); leaving() }}>
        {uiText('The details and credentials you typed will be cleared.')}
      </DiscardChanges>}
    </div>
  )
}
