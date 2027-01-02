import { History, RefreshCw } from 'lucide-react'
import { useLayoutEffect, useRef, useState } from 'react'
import { errorWords } from '../shared/errorWords'
import type { HQHostReply, HQSkillHistory, HQSkillPreview, HQSkillVersion } from '../shared/hqHost'
import { errorText } from '../shared/identity'
import { uiText } from '../shared/localization'
import { Button, Dialog, Feedback, Row, Section, Spinner, useResource } from './ui'

type Skill = NonNullable<HQHostReply['skill']>
type Props = { name: string; busy: boolean; editing: boolean; readOnly: boolean; saved: (skill: Skill) => void }
type Version = HQSkillHistory['versions'][number]
const unread = () => Error('HQ couldn’t read this. Try again.')
const actors = {
  desktop: 'Saved on desktop', phone: 'Saved on a paired device', bot: 'Saved by Bot', learned: 'Skill learning',
  import: 'Imported skill', unknown: 'Unknown source',
}
const when = (v: HQSkillVersion) => v.at ? new Date(v.at).toLocaleString() : uiText('Starting version')
const detail = (v: HQSkillVersion) =>
  [v.restored && uiText('Restored'), uiText(actors[v.actor]), v.size.toLocaleString() + ' ' + uiText('characters')].filter(Boolean).join(' · ')

export function HQSkillVersions(props: Props) {
  const [open, show] = useState(false)
  return <>
    <Row icon={History} action={props.busy ? undefined : () => show(true)}
      detail={uiText('Compare earlier instructions or clear saved copies.')}>{uiText('Version history')}</Row>
    {open && <Versions key={props.name} {...props} close={() => show(false)} />}
  </>
}

function Versions({ name, editing, readOnly, saved, close }: Props & { close: () => void }) {
  const list = useResource(async () => {
    const { skillHistory } = await window.hq.call('hqHost', { action: 'skillHistory', name })
    if (skillHistory?.name !== name) throw unread()
    return skillHistory
  }, [name])
  const [result, update] = useState<HQSkillHistory>()
  const [selected, select] = useState<Version>()
  const [review, confirm] = useState<'clear' | 'restore'>()
  const [undo, offer] = useState<string>()
  const [message, tell] = useState('')
  const [error, fail] = useState('')
  const [busy, wait] = useState(false)
  const pending = useRef(false)
  const body = useRef<HTMLDivElement>(null)
  const history = result ?? list.value
  const writable = !editing && !readOnly && !!history?.canChange && !error
  const clearing = review === 'clear'
  useLayoutEffect(() => {
    if (!message && !error) return
    body.current?.scrollTo({ top: 0 })
    const action = body.current?.querySelector<HTMLElement>('[role="alert"] button, [role="status"] button')
    const status = body.current?.querySelector<HTMLElement>('[role="status"]')
    ;(action ?? status)?.focus()
  }, [message, error, result])
  function reload() {
    select(undefined)
    update(undefined)
    offer(undefined)
    tell('')
    fail('')
    list.reload()
  }
  async function change(action: 'clear' | 'restore' | 'undo') {
    if (!history || !writable || pending.current) return
    const id = action === 'undo' ? undo : selected?.id
    if (action === 'clear' ? !history.canClear : !history.versions.some(v => v.id === id && v.canRestore)) return
    pending.current = true
    wait(true)
    try {
      const { revision, current } = history
      const { skill, skillHistory: next } = await window.hq.call('hqHost', action === 'clear'
        ? { action: 'clearSkillHistory', name, revision, confirm: true }
        : { action: 'restoreSkill', name, revision, id: id!, confirm: true })
      if (skill?.name !== name || next?.name !== name || skill.revision !== next.current.id ||
          (action === 'clear' ? next.versions.length || next.current.id !== current.id
            : next.current.id === current.id || next.versions[0]?.id !== current.id)) throw unread()
      saved(skill)
      update(next)
      offer(action === 'restore' ? current.id : undefined)
      tell(action === 'clear' ? 'History cleared.' : action === 'undo' ? 'Restore undone.' : 'Skill restored.')
    } catch (e) {
      fail(errorText(e))
      tell('')
      offer(undefined)
    } finally {
      select(undefined)
      confirm(undefined)
      pending.current = false
      wait(false)
    }
  }
  return (
    <Dialog header label={uiText('Version history')} className="hq-note-history" onClose={() => !busy && close()}>
      <div className="dialog-body" ref={body}>
        <div className="agent-actions">
          <strong className="spacer">{name}</strong>
          <Button plain icon={RefreshCw} label={uiText('Refresh versions')} disabled={busy || list.loading} onClick={reload} />
        </div>
        <Feedback {...list} />
        {error && <p className="error" role="alert">{errorWords(error)} <button className="link" onClick={reload}>{uiText('Refresh versions')}</button></p>}
        {message && <div className="agent-banner" tabIndex={-1} role="status">
          <span className="spacer">{uiText(message)}</span>
          {undo && writable && <button className="link" disabled={busy} onClick={() => void change('undo')}>{uiText('Undo')}</button>}
        </div>}
        {history && !error && <>
          {readOnly && <p className="hint">{uiText('Read only')}</p>}
          {editing && <p className="hint">{uiText('Finish editing the skill before changing history.')}</p>}
          <Section title={uiText('Current version')}>
            <Row detail={detail(history.current)}>{when(history.current)}</Row>
          </Section>
          <Section title={uiText('Earlier versions')}>
            {history.versions.map(v => <Row key={v.id} detail={detail(v)} action={busy ? undefined : () => select(v)}>{when(v)}</Row>)}
            {!history.versions.length && <Row>{uiText('No earlier versions')}</Row>}
          </Section>
          <p className="hint">{uiText('HQ keeps up to %@ earlier versions on the computer that runs this Bot. The Bot reads only the current version. Backups omit history.').replace('%@', String(history.keep))}</p>
          {writable && history.canClear && !!history.versions.length &&
            <button className="secondary danger" disabled={busy} onClick={() => confirm('clear')}>{uiText('Clear history')}</button>}
        </>}
      </div>
      {history && selected && <Compare history={history} version={selected} writable={writable}
        close={() => !busy && select(undefined)} restore={() => confirm('restore')} reload={reload} />}
      {review && <Dialog header label={uiText(clearing ? 'Clear skill history?' : 'Restore this skill?')} onClose={() => !busy && confirm(undefined)}
        footer={<>
          <button className="secondary" data-focus disabled={busy} onClick={() => confirm(undefined)}>{uiText('Cancel')}</button>
          <button className={clearing ? 'secondary danger' : 'primary'} disabled={busy || !writable} onClick={() => void change(review)}>
            {busy ? <Spinner /> : uiText(clearing ? 'Clear history' : 'Restore version')}
          </button>
        </>}>
        <div className="dialog-body">
          <p>{uiText(clearing ? 'Delete all earlier versions of %@? The current skill stays. This can’t be undone.'
            : 'Replace the description and instructions for everyone using %@? Access, scripts and other files stay as they are.').replace('%@', () => name)}</p>
        </div>
      </Dialog>}
    </Dialog>
  )
}

function Compare({ history: { name, revision }, version, writable, close, restore, reload }: {
  history: HQSkillHistory; version: Version; writable: boolean; close: () => void; restore: () => void; reload: () => void
}) {
  const data = useResource(async () => {
    const { skillVersion } = await window.hq.call('hqHost', { action: 'skillVersion', name, revision, id: version.id })
    if (skillVersion?.name !== name || skillVersion.revision !== revision || skillVersion.id !== version.id) throw unread()
    return skillVersion
  }, [name, revision, version.id])
  const preview = data.value
  const same = preview && preview.current.description === preview.earlier.description && preview.current.instructions === preview.earlier.instructions
  return (
    <Dialog header label={uiText('Compare skill versions')} className="hq-note-history" onClose={close}
      footer={<>
        <button className="secondary" data-focus onClick={close}>{uiText('Back')}</button>
        {preview && !same && writable && version.canRestore && <button className="primary" onClick={restore}>{uiText('Restore version…')}</button>}
      </>}>
      <div className="dialog-body">
        <Feedback {...data} reload={reload} />
        {preview && <>
          <p className="hint">{name} · {when(version)} · {detail(version)}</p>
          {same && <p>{uiText('These versions match.')}</p>}
          {!version.canRestore && <p>{uiText('Some Bots using this skill didn’t have access to that version. You can compare it here.')}</p>}
          <Comparison {...preview} />
        </>}
      </div>
    </Dialog>
  )
}

function Comparison({ earlier, current, change }: HQSkillPreview) {
  const words = (label: string, text: string) => <Section title={uiText(label)}><div className="hq-note-words" dir="auto">{text}</div></Section>
  return <>
    {change && <>
      <p>{uiText('Instructions differ from line %@.').replace('%@', change.line.toLocaleString())}</p>
      {change.add && words('Would add', change.add)}
      {change.remove && words('Would remove', change.remove)}
    </>}
    <div className="hq-note-compare">
      <div>{words('Earlier description', earlier.description)}{words('Earlier instructions', earlier.instructions)}</div>
      <div>{words('Current description', current.description)}{words('Current instructions', current.instructions)}</div>
    </div>
  </>
}
