import { History, RefreshCw } from 'lucide-react'
import { useLayoutEffect, useRef, useState } from 'react'
import { errorWords } from '../shared/errorWords'
import type { HQNoteHistory, HQNotePreview, HQNotes, HQNoteVersion } from '../shared/hqHost'
import { errorText } from '../shared/identity'
import { uiText } from '../shared/localization'
import type { Bot } from '../shared/types'
import { Button, Dialog, Feedback, Row, Section, Spinner, useResource } from './ui'

type Recovery = { index: number; text: string }
type Props = { bot: Bot; readOnly: boolean; editing: boolean; busy: boolean; saved: (notes: HQNotes) => void }
const unread = () => Error('HQ couldn’t read this. Try again.')
const actors = { bot: 'Saved by Bot', phone: 'Saved on a paired device', desktop: 'Saved on desktop', import: 'Imported notes', unknown: 'Unknown source' }
function detail(version: HQNoteVersion) {
  const count = version.size ? version.size.toLocaleString() + ' ' + uiText('characters') : uiText('Empty notes')
  return [version.restored && uiText('Restored'), uiText(actors[version.actor]), count].filter(Boolean).join(' · ')
}
const when = (version: HQNoteVersion) => version.at ? new Date(version.at).toLocaleString() : uiText('Starting version')

export function HistoryNotice() {
  return <p className="hint">{uiText('Earlier copies may stay in Version history. Clear history to remove them.')}</p>
}

export function HQNoteVersions(props: Props) {
  const [open, show] = useState(false)
  return (
    <>
      <button className="secondary" disabled={props.busy} onClick={() => show(true)}>
        <History size={14} /> {uiText('Version history')}
      </button>
      {open && <HistoryDialog key={props.bot.id} {...props} close={() => show(false)} />}
    </>
  )
}

function HistoryDialog({ bot, readOnly, editing, saved, close }: Props & { close: () => void }) {
  const profile = bot.id
  const list = useResource(async () => {
    const { noteHistory } = await window.hq.call('hqHost', { action: 'noteHistory', profile })
    if (noteHistory?.agentId !== profile) throw unread()
    return noteHistory
  }, [profile])
  const [result, update] = useState<HQNoteHistory>()
  const [selected, select] = useState<HQNoteVersion>()
  const [review, confirm] = useState<'restore' | 'clear' | Recovery>()
  const [undo, offer] = useState<string>()
  const [message, tell] = useState('')
  const [error, fail] = useState('')
  const [busy, wait] = useState(false)
  const pending = useRef(false)
  const body = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    if (!message && !error) return
    body.current?.scrollTo({ top: 0 })
    body.current?.querySelector<HTMLElement>('[role="status"] button, [role="alert"] button')?.focus()
  }, [message, error, result])
  const history = result ?? list.value
  const current = history?.current
  const writable = !readOnly && !editing && !error
  const versions = history?.versions ?? []
  function reload() {
    update(undefined)
    select(undefined)
    offer(undefined)
    tell('')
    fail('')
    list.reload()
  }
  // Restore and Undo both select a stored body. Neither sends editable preview text.
  async function change(action: 'restore' | 'undo' | 'clear' | Recovery) {
    if (!current || pending.current || !writable) return
    const id = action === 'undo' ? undo : selected?.id
    if (action !== 'clear' && !id) return
    pending.current = true
    wait(true)
    try {
      const revision = current.revision
      const { noteHistory: next } = await window.hq.call('hqHost', action === 'clear'
        ? { action: 'clearNoteHistory', profile, revision, confirm: true }
        : typeof action === 'object'
          ? { action: 'recoverNote', profile, revision, id: id!, index: action.index, confirm: true }
          : { action: 'restoreNotes', profile, revision, id: id!, confirm: true })
      if (next?.agentId !== profile || (action === 'clear'
        ? next.current.revision !== revision || !!next.versions.length
        : next.current.revision === revision || next.versions[0]?.id !== revision)) throw unread()
      update(next)
      saved(next.current)
      offer(action === 'restore' || typeof action === 'object' ? next.versions[0]?.id : undefined)
      tell(action === 'clear' ? 'History cleared.' : action === 'undo' ? 'Restore undone.' : typeof action === 'object' ? 'Note restored.' : 'Notes restored.')
    } catch (e) {
      fail(errorText(e))
      offer(undefined)
      tell('')
    } finally {
      pending.current = false
      wait(false)
      select(undefined)
      confirm(undefined)
    }
  }
  const clearing = review === 'clear'
  const recovery = typeof review === 'object' ? review : undefined
  return (
    <Dialog header label={uiText('Version history')} className="hq-note-history" onClose={() => !busy && close()}>
      <div className="dialog-body" ref={body}>
        <div className="agent-actions">
          <strong className="spacer">{bot.name}</strong>
          <Button plain icon={RefreshCw} label={uiText('Refresh versions')} disabled={busy || list.loading} onClick={reload} />
        </div>
        <Feedback {...list} />
        {error && <p className="error" role="alert">{errorWords(error)} <button className="link" onClick={reload}>{uiText('Refresh versions')}</button></p>}
        {message && <div className="agent-banner" role="status">
          <span className="spacer">{uiText(message)}</span>
          {undo && writable && <button className="link" disabled={busy} onClick={() => void change('undo')}>{uiText('Undo')}</button>}
        </div>}
        {history && current && (
          <>
            {readOnly && <p className="hint">{uiText('Read only')}</p>}
            {editing && <p className="hint">{uiText('Finish editing your note before changing history.')}</p>}
            <Section title={uiText('Current notes')}>
              <Row detail={detail(current)}>{when(current)}</Row>
            </Section>
            <Section title={uiText('Earlier versions')}>
              {versions.map(version => (
                <Row key={version.id} detail={detail(version)} action={busy || error ? undefined : () => select(version)}>
                  {when(version)}
                </Row>
              ))}
              {!versions.length && <Row>{uiText('No earlier versions')}</Row>}
            </Section>
            <p className="hint">{uiText('HQ keeps up to %@ earlier versions on the computer that runs this Bot. The Bot reads only the current version. Backups omit history.').replace('%@', String(history.keep))}</p>
            {writable && !!versions.length && <button className="secondary danger" disabled={busy} onClick={() => confirm('clear')}>{uiText('Clear history')}</button>}
          </>
        )}
      </div>
      {selected && current && (
        <Compare profile={profile} current={current} selected={selected} writable={writable}
          close={() => !busy && select(undefined)} restore={() => confirm('restore')} recover={confirm} refresh={reload} />
      )}
      {review && <Dialog header label={uiText(clearing ? 'Clear note history?' : recovery ? 'Restore this note?' : 'Restore these notes?')}
        onClose={() => !busy && confirm(undefined)}
        footer={<>
          <button className="secondary" data-focus disabled={busy} onClick={() => confirm(undefined)}>{uiText('Cancel')}</button>
          <button className={clearing ? 'secondary danger' : 'primary'} disabled={busy || !writable} onClick={() => void change(review)}>
            {busy ? <Spinner /> : uiText(clearing ? 'Clear history' : recovery ? 'Restore note' : 'Restore version')}
          </button>
        </>}>
        <div className="dialog-body">
          {recovery ? <>
            <p>{uiText('This adds one note and keeps all current notes.')}</p>
            <div className="hq-note-words" dir="auto">{recovery.text}</div>
          </> : <p>{uiText(clearing ? 'All earlier versions for %@ will be deleted. Current notes stay. This can’t be undone.'
            : 'This replaces the notes %@ reads. The current notes will stay in history.').replace('%@', () => bot.name)}</p>}
        </div>
      </Dialog>}
    </Dialog>
  )
}

function Compare({ profile, current, selected, writable, restore, recover, close, refresh }: {
  profile: string; current: HQNotes; selected: HQNoteVersion; writable: boolean
  restore: () => void; recover: (note: Recovery) => void; close: () => void; refresh: () => void
}) {
  const data = useResource(async () => {
    const { noteVersion } = await window.hq.call('hqHost', { action: 'noteVersion', profile, revision: current.revision, id: selected.id })
    if (noteVersion?.agentId !== profile || noteVersion.revision !== selected.id) throw unread()
    return noteVersion
  }, [profile, current.revision, selected.id])
  const preview = data.value
  const same = preview?.text === current.text
  const long = current.text.length > current.limit
  return (
    <Dialog header label={uiText('Compare notes')} className="hq-note-history" onClose={close}
      footer={<>
        <button className="secondary" data-focus onClick={close}>{uiText('Back')}</button>
        {writable && preview && !same && !long && <button className="primary" onClick={restore}>{uiText('Restore version…')}</button>}
      </>}>
      <div className="dialog-body">
        <Feedback {...data} reload={refresh} />
        {preview && <>
          <p className="hint">{when(selected)} · {detail(selected)}</p>
          {same ? <p>{uiText('These notes match the current version.')}</p> : <Changes preview={preview} recover={writable && !long ? recover : undefined} />}
          {long && <p className="hint">{uiText('Shorten the current notes to the limit before restoring a version.')}</p>}
          <div className="hq-note-compare">
            {[[uiText('Earlier notes'), preview.text], [uiText('Current notes'), current.text]].map(([label, text]) => (
              <Section key={label} title={label}><div className="hq-note-words" dir="auto">{text || uiText('Empty notes')}</div></Section>
            ))}
          </div>
        </>}
      </div>
    </Dialog>
  )
}

function Changes({ preview: { added, removed }, recover }: { preview: HQNotePreview; recover?: (note: Recovery) => void }) {
  return <>
    {!!added.length && <Section title={uiText('Would add')}>
      {added.map((text, index) => <div key={index} className="hq-note-words">
        <div dir="auto">{text}</div>
        {recover && <button className="link" onClick={() => recover({ index, text })}>{uiText('Restore just this note…')}</button>}
      </div>)}
    </Section>}
    {!!removed.length && <Section title={uiText('Would remove')}><div className="hq-note-words" dir="auto">{removed.join('\n')}</div></Section>}
    {!added.length && !removed.length && <p>{uiText('Only order or formatting changed.')}</p>}
  </>
}
