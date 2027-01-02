import { useLayoutEffect, useRef, useState } from 'react'
import { Check, Mic, X } from 'lucide-react'
import { canUseMicrophone } from '../shared/availability'
import type { LinkedView } from '../shared/linkedBots'
import { uiText } from '../shared/localization'
import { get, set, toast, useHQ } from '../store'
import { recordLinked, type Recording } from '../voice'
import { retainLinkedDictation } from '../linkedDictationLifetime'
import { useLiveTool } from '../liveTools'
import { Button } from './ui'

export function linkedDictationAvailable(view: LinkedView | undefined, host: Parameters<typeof canUseMicrophone>[0]) {
  const choice = view?.speech?.choice
  return !!view?.speech && !!host && canUseMicrophone({ ...host, gatewayName: 'owner',
    engine: undefined, readOnly: !view.writable }, { recognition: choice === 'mac' ? 'mac' : 'clip', gatewayTranscription: choice === 'gateway' })
}

// The host window owns visual toolbar preferences. The source account alone
// owns consent. Neither the host's recognition nor its fallback is consulted.
// The spoken language belongs to the person here, so it follows this window.
export function LinkedDictation({ view, token, ready, append, start }: {
  view: LinkedView; token: string; ready: boolean; append: (text: string) => void
  /** Set when dictation is in Composer actions rather than the toolbar. */
  start: { current: (() => void) | undefined }
}) {
  const [active, show] = useState(false)
  const [owner] = useState(() => crypto.randomUUID())
  const host = useHQ(s => s.host)
  const hidden = useHQ(s => s.prefs.toolbar?.dictate === false || s.prefs.appearance['hq.voice.micButtonMode'] === 'memo')
  const occupied = useHQ(s => !!s.recording && s.recording !== owner)
  const capture = useRef<Recording | undefined>(undefined)
  const release = useRef<(() => void) | undefined>(undefined)
  const generation = useRef(0)
  const latest = useRef(append)
  const choice = view.speech?.choice
  const available = linkedDictationAvailable(view, host)
  const binding = JSON.stringify([token, view.scope, view.owner, view.speech?.revision])
  const live = useRef('')
  live.current = ready && available ? binding : ''
  latest.current = append
  function cancel() {
    release.current?.()
    release.current = undefined
    generation.current++
    capture.current?.stop(true)
    capture.current = undefined
    if (get().recording === owner) set({ recording: undefined })
    show(false)
  }
  useLiveTool('microphone', active, cancel)
  useLayoutEffect(() => cancel, [binding, ready, available])
  async function toggle() {
    if (active) return capture.current ? capture.current.stop() : cancel()
    if (!ready || !available || get().recording || !view.owner || (choice !== 'mac' && choice !== 'gateway')) return
    const id = ++generation.current
    release.current = retainLinkedDictation(cancel)
    set({ recording: owner })
    show(true)
    const current = () => generation.current === id && live.current === binding && get().recording === owner
    try {
      const mic = await recordLinked({ profile: view.owner.bot, source: choice, language: get().prefs.recognitionLanguage || 'system', conversation: false,
        run: words => window.hq.call('linkedDictation', { token, scope: view.scope, owner: view.owner, revision: view.speech!.revision, words }) }, current)
      if (!current()) mic.stop(true)
      else capture.current = mic
      const text = await mic.done
      if (text && current()) latest.current(text)
    } catch (error) {
      if (current()) toast(error)
    } finally {
      if (generation.current === id) cancel()
    }
  }
  start.current = available && hidden && !active && ready && !occupied ? () => void toggle() : undefined
  if (!available) return null
  return <>
    {(!hidden || active) && <Button icon={active ? Check : Mic} size={16} className={active ? 'primary-mic' : 'mic'}
      label={uiText(active ? 'Finish recording' : 'Start voice input')} disabled={!ready || occupied}
      onClick={() => void toggle()} />}
    {active && <Button plain icon={X} label={uiText('Discard recording')} onClick={cancel} />}
  </>
}
