import { uiText } from '../shared/localization'
import { touchPins } from './botPins'
import { errorWords } from '../shared/errorWords'
import { useState } from 'react'
import { maxChatTitleLength, type ReviewStamp } from '../shared/sessionReview'
import { isOpenClaw } from '../shared/availability'
import { errorText } from '../shared/identity'
import type { Thread } from '../shared/types'
import { get, modal, nameDraft, update, useHQ } from '../store'
import { noteSessionTitle } from '../shared/sessionTitles'
import { namedTitle } from '../shared/sessionPresentation'
import { relabelSessionTabs } from '../shared/windowTabs'
import { editWindowBook } from '../windowTabSync'
import { sessionDirectoryOwnerScope } from '../store'
import { rememberChatTitle } from '../sessionActions'
import { useSessionChanges } from '../sessionChanges'
import { Dialog } from './ui'

export async function saveChatTitle(
  profile: string,
  sid: string,
  name: string,
  listed?: ReviewStamp,
  archived?: boolean,
) {
  const scope = sessionDirectoryOwnerScope(profile)
  const title = await window.hq.call('rename', {
    profile,
    sid,
    title: name.trim(),
    listed,
    ...(archived && { archived }),
  })
  if (scope !== sessionDirectoryOwnerScope(profile) || !namedTitle(title)) return
  noteSessionTitle(scope, sid, title, true)
  const gateway = get().gatewayTabs?.id
  void editWindowBook((book) => ({
    ...book,
    tabs: relabelSessionTabs(book.tabs, profile, gateway, [{ id: sid, title }], () => title),
  }))
  rememberChatTitle(profile, sid, title)
  for (const [key, thread] of Object.entries(get().threads)) {
    if (thread.profile === profile && thread.sid === sid) update(key, { title })
  }
  useSessionChanges.setState((s) => ({ version: s.version + 1 }))
  touchPins(profile)
}

export function RenameChat({
  t,
  close = () => modal(),
  listed,
  archived,
}: {
  t: Pick<Thread, 'profile' | 'sid' | 'title' | 'requested' | 'draftProject' | 'draftTitle'>
  close?: () => void
  listed?: ReviewStamp
  // An archived chat keeps its place when it is renamed from its own row.
  archived?: boolean
}) {
  const claw = useHQ((s) => isOpenClaw(s.host))
  const draft = !t.requested && !t.sid
  const [target] = useState(() => get().key)
  const [name, type] = useState((draft ? t.draftTitle : t.title) ?? '')
  const [busy, wait] = useState(false)
  const [error, fail] = useState('')
  const canSave = !busy && (!!name.trim() || (draft && !!t.draftTitle))
  async function save() {
    if (!canSave) return
    wait(true)
    fail('')
    try {
      if (draft) nameDraft(target, name)
      else if (t.sid && t.requested) await saveChatTitle(t.profile, t.sid, name, listed, archived)
      else throw Error('Reopen the chat before renaming it.')
      close()
    } catch (e) {
      fail(errorText(e))
    } finally {
      wait(false)
    }
  }
  return (
    <Dialog
      onClose={close}
      header
      label={draft && !t.draftTitle ? 'Name chat' : uiText("Rename chat")}
      footer={
        <>
          <button className="secondary" disabled={busy} onClick={close}>
            {uiText("Cancel")}
          </button>
          <button className="primary" disabled={!canSave} onClick={() => void save()}>
            {uiText("Save")}
          </button>
        </>
      }
    >
      <div className="dialog-body">
        <input
          data-focus
          aria-label={uiText("Chat title")}
          className="field"
          value={name}
          maxLength={claw ? 120 : maxChatTitleLength}
          onChange={(e) => type(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === 'Enter' && !e.nativeEvent.isComposing) void save()
          }}
        />
        {error && (
          <p role="alert" className="error">
            {errorWords(error)}
          </p>
        )}
      </div>
    </Dialog>
  )
}
