import { useEffect, useState } from 'react'
import { get, setDraft, useHQ } from '../store'
import { errorText } from '../shared/identity'
import { errorWords } from '../shared/errorWords'
import { uiText } from '../shared/localization'
import { activeAssignments, maxSpecialists, sameTeam, stageMember, teamReview, type HQAssignment, type HQTeamRequest,
  type StagedTeam, type TeamReview } from '../shared/hqTeam'
import { windowHidden } from '../windowVisibility'
import { DiscardChanges } from './DiscardChanges'
import { Face } from './Face'
import { Dialog, Feedback, Row, Section, Select, Toggle, useResource } from './ui'
import './hqTeamChat.css'

const ask = async (request: HQTeamRequest) => {
  const { team } = await window.hq.call('hqHost', request)
  if (!team) throw Error('HQ couldn’t read this. Try again.')
  return team
}
const states: Record<HQAssignment['status'], string> = {
  review: 'Needs approval', working: 'Working…', done: 'Done', stopped: 'Stopped', failed: 'Failed', declined: 'Denied',
}
const fill = (key: string, value: string) => uiText(key).replace('%@', () => value)
const handle = (id: string) => '@' + (id === 'team' ? 'bot:team' : id)

/** An editor for this chat only. Addressing a member just prepares the local composer. */
export function HQTeamChat({ sid, chatKey, close }: { sid: string; chatKey: string; close(): void }) {
  const [saving, save] = useState(false)
  const [error, fail] = useState('')
  const [stopping, stop] = useState('')
  const [staged, stage] = useState<StagedTeam>()
  const [review, show] = useState<TeamReview>()
  const [leaving, leave] = useState(false)
  const roster = useHQ(s => s.bots)
  const thread = useHQ(s => s.threads[chatKey])
  const writable = useHQ(s => s.status === 'online' && !s.host?.readOnly)
  const data = useResource(() => ask({ action: 'team', sessionKey: sid }), [sid, thread?.running, roster], true)
  const team = data.value
  const editable = team?.editable && writable && !thread?.readonly && !thread?.archived
  const members = team?.bots.filter(bot => bot.available && team.members.includes(bot.id)) ?? []
  const active = !!team && activeAssignments(team).length > 0
  const chosen = staged?.members ?? team?.members ?? []
  const lead = team?.bots.find(bot => bot.id === team.lead)?.name ?? ''
  // The same name the chat shows at its top.
  const chat = thread?.requested ? thread.title || fill('Chat with %@', lead) : lead
  useEffect(() => {
    if (saving || (!active && !thread?.running)) return
    const timer = setInterval(() => { if (!windowHidden() && !data.loading) data.reload() }, 2000)
    return () => clearInterval(timer)
  }, [active, thread?.running, saving, data.loading, data.reload])

  // Another window or device changed this team. Edits made to the old one no longer mean what they did.
  useEffect(() => {
    if (saving || !staged || !team || sameTeam(team.members, staged.base)) return
    stage(undefined)
    show(undefined)
    leave(false)
    fail(sameTeam(team.members, staged.members) ? '' : 'The team changed elsewhere. Your changes weren’t applied.')
  }, [team, staged, saving])
  function leaveTeam() {
    if (saving) return
    if (staged) leave(true)
    else close()
  }

  async function send(request: HQTeamRequest) {
    if (saving) return
    save(true)
    fail('')
    try {
      data.reloadWith(await ask(request))
      stop('')
      if (request.action === 'teamMembers') stage(undefined)
    } catch (e) {
      fail(errorText(e))
      data.reload()
    } finally {
      show(undefined)
      save(false)
    }
  }
  function draft(to: string, goal?: string) {
    const state = get()
    const current = state.threads[chatKey]
    if (!editable || staged || state.key !== chatKey || current?.sid !== sid || current.readonly || current.archived) return
    if (goal && current.draft) return fail('Finish your draft before reassigning a task.')
    setDraft(to + ' ' + (goal || current.draft), chatKey)
    close()
    requestAnimationFrame(() => { if (get().key === chatKey) document.getElementById('composer')?.focus() })
  }

  return <Dialog label={uiText('Team chat')} className="hq-team" header onClose={leaveTeam}
    footer={staged && team && <>
      <button className="secondary" disabled={saving} onClick={() => stage(undefined)}>{uiText('Discard changes')}</button>
      <button className="primary" disabled={saving || !editable}
        onClick={() => { fail(''); show(teamReview(team, staged)) }}>{uiText('Review changes')}</button>
    </>}>
    <div className="dialog-body">
      {error && <p className="error" role="alert">{errorWords(error)}</p>}
      {(!team || data.error) && <Feedback {...data} />}
      {team && <>
        <div className="hint">{uiText('Choose up to four specialists for this chat. Start a message with @team or a Bot’s handle. You review each task and any earlier reports before sharing.')}</div>
        <Section title={uiText('Team members')}>
          {team.bots.map(bot => {
            const face = roster.find(one => one.id === bot.id)
            const member = chosen.includes(bot.id)
            const lead = team.lead === bot.id
            const label = bot.name + ' · ' + handle(bot.id)
            return <Row key={bot.id} leading={face && <Face bot={face} size={28} still />}
              detail={bot.available ? bot.model : uiText('Unavailable')}
              right={lead ? <small>{uiText('Lead Bot')}</small> : <Toggle label={label} on={member}
                disabled={saving || !editable || (!member && (!bot.available || chosen.length >= maxSpecialists))}
                change={on => { fail(''); stage(old => stageMember(team, old, bot.id, on)) }} />}>
              {label}
            </Row>
          })}
        </Section>
        <p className="hint">{uiText(team.bots.length === 1 ? 'Create another Bot to start a team.'
          : 'Changing members stops current assignments and starts a new shared history. Past reports stay here.')}</p>
        {editable && members.length > 0 && <div className="hq-team-actions">
          <button type="button" className="primary" disabled={saving || !!staged} onClick={() => draft('@team')}>{uiText('Ask the team')}</button>
          {members.map(bot => <button key={bot.id} type="button" className="secondary" disabled={saving || !!staged}
            onClick={() => draft(handle(bot.id))}>{handle(bot.id)}</button>)}
        </div>}
        {team.tasks.length > 0 && <Section title={uiText('Recent assignments')}>
          {team.tasks.map(task => {
            const live = task.status === 'review' || task.status === 'working'
            return <div className="hq-assignment" key={task.id}>
              <strong>{task.name} · {handle(task.bot)}</strong>{' · '}<span role="status">{uiText(states[task.status])}</span>
              <div>{task.goal}</div>
              {task.result && <div className="hq-team-report">{task.status === 'done' ? task.result : uiText(task.result)}</div>}
              {live ? <div className="hq-team-actions">
                {stopping === task.id ? <>
                  <button className="secondary" onClick={() => stop('')}>{uiText('Cancel')}</button>
                  <button className="secondary danger" disabled={saving} onClick={() => void send({ action: 'teamStop', sessionKey: sid, id: task.id })}>{uiText('Stop assignment')}</button>
                </> : <button className="secondary" disabled={saving} onClick={() => stop(task.id)}>{uiText('Stop')}</button>}
              </div> : editable && members.length > 0 && <div className="hq-team-actions">
                <Select label={uiText('Retry or reassign')} value="" disabled={saving || !!staged}
                  options={[['', uiText('Retry or reassign')], ...members.map(bot => [bot.id, bot.name + ' · ' + handle(bot.id)] as [string, string])]}
                  change={id => { if (id) draft(handle(id), task.goal) }} />
              </div>}
            </div>
          })}
        </Section>}
      </>}
    </div>
    {review && <ReviewTeam review={review} chat={chat} saving={saving} cancel={() => { if (!saving) show(undefined) }}
      apply={() => void send({ action: 'teamMembers', sessionKey: sid, revision: review.revision, members: review.members,
        active: review.active.map(task => task.id) })} />}
    {leaving && <DiscardChanges name={uiText('Team chat')} keep={() => leave(false)} discard={close}>
      {uiText('Your team changes haven’t been applied.')}
    </DiscardChanges>}
  </Dialog>
}

function ReviewTeam({ review, chat, saving, cancel, apply }: {
  review: TeamReview; chat: string; saving: boolean; cancel(): void; apply(): void
}) {
  const { active, added, removed, lead } = review
  return <Dialog label={fill('Change the team in %@?', chat)} className="hq-team" header onClose={cancel} footer={<>
    <button className="secondary" data-focus disabled={saving} onClick={cancel}>{uiText('Cancel')}</button>
    <button className={active.length ? 'secondary danger' : 'primary'} disabled={saving} onClick={apply}>
      {uiText(active.length ? 'Stop work and change team' : 'Change team')}</button>
  </>}>
    <div className="dialog-body change-review">
      <Section>
        {added.map(name => <Row key={'add ' + name}>{fill('Add %@', name)}</Row>)}
        {removed.map(name => <Row key={'remove ' + name}>{fill('Remove %@', name)}</Row>)}
      </Section>
      {active.length > 0 && <Section title={active.length === 1 ? uiText('This stops 1 assignment')
        : fill('This stops %@ assignments', String(active.length))}>
        {active.map(task => <Row key={task.id} detail={task.goal}>{task.name} · {uiText(states[task.status])}</Row>)}
      </Section>}
      <p>{fill('The new team can’t see earlier assignments or reports. You and %@ still see them in this chat.', lead)}</p>
    </div>
  </Dialog>
}
