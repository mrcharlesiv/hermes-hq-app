import { firstLinkedRows } from '../store'
import { LinkedBook } from '../chatSources'
import { PeerChatHeader } from './PeerChatHeader'
import { uiText } from '../shared/localization'
import { quoteSource, rememberQuoteSources } from '../quoteSources'
import { captureSource, linkedQuoteRows } from '../shared/quoteTarget'
import { jumpToQuote } from '../quoteJump'
import { type QuoteJump } from './CompactQuote'
import { appendSelectionQuote, quoteCandidates } from '../shared/selectionQuotes'
import { editQuoteRanges, type QuoteRange } from '../shared/quoteProvenance'
import { LinkedDictation, linkedDictationAvailable } from './LinkedDictation'
import { LinkedSelectionQuote } from './LinkedSelectionQuote'
import { renewAllGatewayOffer } from '../allGateways'
import { applyColors } from '../chatColors'
import { headInk } from '../hq/heads/render'
import { messageColors, presentation } from '../shared/macTheme'
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { useShallow } from 'zustand/react/shallow'
import {
  ArrowDown,
  ArrowLeft,
  ArrowUp,
  Camera,
  Square,
  ChevronDown,
  Cpu,
  Ellipsis,
  File,
  FilePlus2,
  Info,
  Link2,
  Maximize2,
  MessageSquareText,
  Mic,
  Minimize2,
  Paperclip,
  Pencil,
  Plus,
  Search,
  Share,
  Terminal,
  X,
} from 'lucide-react'
import { splitLinks, uniqueLinks, withLinks } from '../shared/draftLinks'
import { commandInput } from '../shared/hermesCommands'
import { bareChoice, questionParts } from '../shared/questions'
import { sideLimit } from '../shared/clawSide'
import { errorText } from '../shared/identity'
import { plainSending } from '../shared/hqSending'
import { maxChatFiles } from '../shared/attachmentLimit'
import { memoFallback } from '../shared/voiceMemo'
import type { MemoClip } from '../voice'
import {
  linkedDraftKey,
  unconfirmedDelivery,
  type LinkedBot,
  type LinkedFile,
  type LinkedRequest,
  type LinkedRow,
  type LinkedDestination,
  type LinkedView,
} from '../shared/linkedBots'
import { modal, toast, useHQ } from '../store'
import { readLinkedDraft as readDraft, saveLinkedDraft, type LinkedDraft as Draft, type LinkedUnsent as Written } from '../linkedDrafts'
import { firstPress } from '../shared/onePress'
import { follow, newTransfer } from '../transfers'
import { speak, stopSpeaking } from '../voice'
import { ChatFind } from './ChatFind'
import { AddLink, DraftLink, useDraftSize } from './DraftTools'
import { pictureOfText } from '../pictureOfText'
import { CameraSheet, useCamera } from './CameraSheet'
import {
  LinkedModel,
  LinkedRename,
  LinkedResultDialog,
  savedPrompts,
  useLinkedCommands,
  type LinkedResult,
} from './LinkedCompose'
import { faceSize } from './Face'
import { HistoryWindow, useTranscriptScroll } from './HistoryWindow'
import { LinkedFace, openLinkedProfile } from './LinkedBots'
import { ApprovalFacts, ApprovalWhy, JobChoices, useJobChoices } from './ApprovalDetails'
import { scheduleTitle } from '../shared/approvalCard'
import { LinkedDirectory } from './LinkedDirectory'
import { LinkedBubble } from './LinkedBubble'
import { LinkedExport } from './LinkedExport'
import { LinkedFileViewer } from './LinkedFileViewer'
import { replyQuote, underQuote, type ReplyQuote } from '../shared/replyQuote'
import { LinkedReadingContext, type LinkedAct, type LinkedAction, type LinkedReading } from './linkedReading'
import { QuestionContext } from './QuestionContext'
import { TypingContent } from './TypingRow'
import { MemoPlayer, VoiceMemo } from './VoiceMemo'
import { MicHold, offerHold, startsHold } from '../shared/micHold'
import { QueueRows } from './QueueRows'
import { NotSentActions } from './NotSent'
import { DismissQuestion } from './QuestionDismissal'
import { anchor, Button, Dialog, Feedback, Menu, menuGroups, Spinner, useMedia, type MenuPoint } from './ui'
import { OpeningHistory } from './OpeningHistory'
import './linkedChat.css'
import { computerWords } from '../computerText'

export function LinkedChat() {
  const target = useHQ((s) => s.linkedTarget)
  const source = useHQ((s) => s.linkedBots?.find((g) => g.id === target?.id))
  const bot = source?.bots.find((b) => b.profile === target?.profile)
  if (!target || !source || !bot)
    return (
      <Dialog header label={uiText("Linked Bot")}>
        <div className="dialog-body">{uiText("This link is no longer available.")}</div>
      </Dialog>
    )
  const id = 'hq.linkedDraft:' + JSON.stringify([source.id, bot.profile])
  return <MainChat key={id} draftKey={id} target={target} bot={bot} gateway={source.name} />
}

export function MainChat({
  embedded = false,
  redacted,
  fresh = false,
  resumeSession,
  draftKey,
  target,
  bot,
  gateway,
}: {
  embedded?: boolean
  /** Shown in place of the chat while its source is away. */
  redacted?: ReactNode
  fresh?: boolean
  resumeSession?: string
  draftKey: string
  target: LinkedDestination
  bot: LinkedBot
  gateway: string
}) {
  const { name } = bot
  const peer = useMemo(() => new LinkedBook(window.hq), [])
  const chat = useRef<HTMLDivElement>(null)
  const prefs = useHQ(useShallow(({ prefs }) => ({
    theme: prefs.theme, accent: prefs.accent, chatStyle: prefs.chatStyle,
    appearance: prefs.appearance, toolbar: prefs.toolbar,
  })))
  const claw = useHQ((s) => s.host?.engine === 'openclaw')
  const systemDark = useMedia('(prefers-color-scheme: dark)')
  const systemContrast = useMedia('(prefers-contrast: more)')
  const { commandSend, spellcheck, hideChatIntro, readableThoughts } = useHQ(
    useShallow((s) => ({
      commandSend: s.prefs.commandSend,
      spellcheck: s.prefs.spellcheck,
      hideChatIntro: s.prefs.hideChatIntro,
      readableThoughts: s.prefs.readableThoughts,
    })),
  )
  const [draft, edit] = useState<Draft>({ text: '' })
  const saveDraft = (key: string, next: Draft) => saveLinkedDraft(key, next, target.id)
  const latest = useRef(draft.text)
  const kept = useRef(draft.links)
  const activeKey = useRef(draftKey)
  const pressed = useRef(false)
  const [choosing, choose] = useState(!!target.directory)
  const [side, openSide] = useState(false)
  const [busy, wait] = useState(false)
  const [reviewed, review] = useState('')
  const operating = useRef<LinkedRequest['action'] | null>(null)
  const [view, show] = useState<LinkedView>()
  const first = embedded && !fresh && !resumeSession && !target.directory && !target.session
    ? firstLinkedRows(target.browse) : undefined
  const [opening, reveal] = useState<{ target: LinkedDestination; rows: LinkedView['opening']; draft?: string } | undefined>(
    () => first && { target, rows: first })
  const drawing = embedded ? (bot.face ?? view?.face) : (view?.face ?? bot.face)
  useLayoutEffect(() => {
    const root = chat.current
    if (!root) return
    const theme = presentation(
      prefs.appearance,
      claw,
      prefs.theme === 'system' ? systemDark : prefs.theme === 'dark',
      systemContrast || (prefs.appearance['hqn.theme.highContrast'] ?? prefs.chatStyle?.contrast) === true,
    )
    const color = drawing?.head ? headInk(drawing.head) : drawing?.color || '#8f59f9'
    // Never use a host profile override for a same-named Bot on another gateway.
    const outgoing = messageColors(prefs.appearance, undefined, theme.dark, color, theme.colors)
    root.style.setProperty('--message-fill', outgoing?.background ?? 'var(--accent)')
    root.style.setProperty('--message-text', outgoing?.foreground ?? 'var(--on-accent)')
    if (prefs.accent === 'bot') applyColors(color, theme.dark, drawing?.head?.color, root)
    else
      for (const key of ['--accent', '--accent-ink', '--on-accent', '--bot-color'])
        root.style.removeProperty(key)
  }, [drawing?.color, drawing?.head?.color, prefs, claw, systemDark, systemContrast])
  const [error, fail] = useState('')
  const [sending, pending] = useState<LinkedRow>()
  // HQ's own Bots: written while the last message was still going out. They follow it in order.
  const [later, addLater] = useState<Written[]>([])
  const backlog = useRef<Written[]>([])
  /** The one on its way, and the ones that did not go out. Those stay in the chat, where the person can try again. */
  const outgoing = useRef<Written | undefined>(undefined)
  const [unsent, showUnsent] = useState<Unsent[]>([])
  const failed = useRef<Unsent[]>([])
  const [recorder, record] = useState<{ token: string; scope?: string }>()
  // Preview only the original take for a grant returned by this open link.
  // Neither audio nor attachment IDs belong in the persisted text draft.
  const takes = useRef(new Map<string, MemoClip>())
  const micBusy = useHQ((s) => !!s.recording || !!s.gatewayOpen || !!s.host?.readOnly)
  const recording = useHQ(s => !!s.recording)
  const host = useHQ(s => s.host)
  const speech = linkedDictationAvailable(view, host)
  const memoMic = prefs.appearance['hq.voice.micButtonMode'] === 'memo'
  const toolbarMic = prefs.toolbar?.dictate !== false
  const [attempt, retry] = useState(0)
  const [find, search] = useState<{ selection: string }>()
  const [file, openFile] = useState<LinkedFile>()
  const [exporting, share] = useState(false)
  const [menu, showMenu] = useState<MenuPoint>()
  const [asked, ask] = useState<{ text: string }>()
  const [playing, play] = useState<string>()
  const [plus, openPlus] = useState<MenuPoint>()
  const dictate = useRef<(() => void) | undefined>(undefined)
  const [tool, use] = useState<'model' | 'rename' | 'link' | 'camera'>()
  const hasCamera = useCamera(!!plus)
  const [result, answer] = useState<LinkedResult>()
  const [wantedModel, seek] = useState('')
  const [dropping, dropOver] = useState(false)
  const [replying, replyTo] = useState<ReplyQuote>()
  const canReact = useHQ((s) => s.prefs.appearance['hqn.reactions'] === true)
  const pictures = useRef(new Map<string, string>())
  const current = useRef('')
  // The offer this chat currently holds, and the retired chat it can resume.
  const grant = useRef(target)
  const retired = useRef<{ token: string; ready: boolean }>(undefined)
  const resume = useRef<(manual: boolean) => void>(() => {})
  const automatic = useRef<number[]>([])
  // Retry the selected owner draft/session, not the picker intent again.
  const initialRoute = useRef({ fresh: fresh && !resumeSession, session: resumeSession })
  const rememberRoute = (value?: LinkedView) => {
    if (fresh && value && !value.blocked && !value.disconnected)
      initialRoute.current = { fresh: !!value.session && !value.session.id, session: value.session?.id }
  }
  const inFlight = useRef<string | null>(null)
  const own = useRef(false)
  const input = useRef<HTMLTextAreaElement>(null)
  const quoteHistory = useRef(new Map<string, QuoteRange[]>())
  useLayoutEffect(() => {
    quoteHistory.current.clear()
  }, [view?.scope, view?.owner?.account, view?.owner?.generation, view?.owner?.session])
  const size = useDraftSize(input, keyFor(view?.session), draft.text, choosing || !!view?.blocked)
  useEffect(() => {
    let token: string = (current.current = crypto.randomUUID())
    let initializing = fresh,
      asking = false,
      closed = false
    grant.current = target
    retired.current = undefined
    automatic.current = []
    const unchanged = () => !closed && (!embedded || useHQ.getState().allGatewayTarget?.target === target)
    const retained = attempt && opening?.target === target ? opening : undefined
    let openingKey = retained?.draft
    // A retry can keep the words on screen while the offer is renewed, but
    // only a draft confirmed on this token can survive another failed open.
    let confirmedDraft = false, awaitingReply = false, interrupted = false
    function loadDraft(key?: string) {
      activeKey.current = key ?? draftKey
      const saved: Draft = key ? readDraft(key) : { text: '' }
      latest.current = saved.text
      kept.current = saved.links
      quoteHistory.current.clear()
      edit(saved)
    }
    const refused = (view: LinkedView): LinkedView => ({
      ...view,
      rows: [],
      attachments: [],
      session: view.session,
      blocked: 'This link changed. Reopen the Bot from the list.',
      disconnected: true,
      moved: false,
    })
    // Keep the transcript, so the reader's place survives the new connection.
    const waiting = (previous: LinkedView | undefined, next: LinkedView): LinkedView =>
      previous
        ? {
            ...previous,
            blocked: uiText('Connecting…'),
            disconnected: true,
            moved: true,
            writable: false,
            running: false,
            approval: undefined,
            prompt: undefined,
          }
        : { ...next, blocked: uiText('Connecting…') }
    // One attempt per announcement that the source settled, never a timer. The
    // cap stops a source that keeps changing from being asked indefinitely.
    resume.current = (manual: boolean) => {
      const parked = retired.current
      if (!parked || asking || closed || inFlight.current !== null || operating.current) return
      // An All Gateways offer needs its row. Wait for the directory, and take
      // a settled list without this Bot as the answer.
      const section = target.browse
        ? useHQ.getState().allGatewaySections?.find((s) => s.id === target.id)
        : undefined
      if (manual && target.browse && section?.state !== 'online') {
        // Asked too early: keep what is on screen and go when it is listed.
        parked.ready = true
        automatic.current = []
        fail('')
        show((previous) => previous && waiting(previous, previous))
        return
      }
      if (!manual && target.browse) {
        if (section?.state !== 'online' || !parked.ready) return
        if (!section.bots.some((b) => b.profile === target.profile)) {
          show((previous) => previous && refused(previous))
          return
        }
      }
      const now = Date.now()
      if (manual) automatic.current = []
      else {
        automatic.current = automatic.current.filter((at) => now - at < 30_000)
        if (!parked.ready || automatic.current.length >= 4) return
        automatic.current.push(now)
      }
      asking = true
      parked.ready = false
      const next = crypto.randomUUID()
      void (async () => {
        const offer = target.browse ? await renewAllGatewayOffer(target) : target
        if (!unchanged()) return
        current.current = token = next
        const opened = await peer.request({
          action: 'open',
          ...offer,
          token: next,
          resume: parked.token,
          reading: { thoughts: !!readableThoughts },
        })
        if (!unchanged() || token !== next) return
        grant.current = offer
        retired.current = undefined
        fail('')
        show(opened)
      })()
        .catch((err) => {
          if (!unchanged()) return
          current.current = token = parked.token
          if (!parked.ready && manual) {
            fail(errorText(err))
            show(
              (previous) =>
                previous && {
                  ...previous,
                  moved: false,
                  blocked: 'This link changed. Reopen the Bot from the list.',
                },
            )
          }
        })
        .finally(() => {
          asking = false
          // A ready notice can beat a failed open. Consume it only after the
          // attempt releases its guard, and only for the same retired chat.
          if (unchanged() && retired.current === parked && parked.ready) resume.current(false)
        })
    }
    // A buffered push can arrive before open resolves. A disconnected view
    // is also blocked; only main knows if transport is the sole reason.
    function interruptOpening(next: LinkedView) {
      if (!openingKey) return false
      const same = next.owner && linkedDraftKey(next.owner) === openingKey
      if (same && !next.disconnected && !next.blocked && !next.moved) return false
      interrupted = true
      if (!same || next.moved || !next.disconnected || !next.offlineDraft) {
        openingKey = undefined
        loadDraft()
        reveal(undefined)
      }
      if (!next.moved) show(same ? next : refused({ rows: [], running: false }))
      return true
    }
    const stop = peer.listen((event) => {
      if (initializing) return
      if (asking && event.token === retired.current?.token && event.view.ready) retired.current!.ready = true
      if (event.token !== token) return
      if (event.view.opening) {
        if (embedded && unchanged() && !interrupted) {
          // A disproved main leaves edits in the original owner's draft.
          const draft = event.view.openingDraft
          if (openingKey !== draft) loadDraft(draft)
          openingKey = draft
          confirmedDraft = !!draft
          reveal({ target, rows: event.view.opening, draft })
        }
        return
      }
      if (interruptOpening(event.view) && !event.view.moved) {
        if (event.view.resumable) retired.current = { token, ready: false }
        return
      }
      if (event.view.moved) {
        if (retired.current?.token === token) retired.current.ready ||= !!event.view.ready
        else retired.current = { token, ready: !!event.view.ready }
        show((previous) => waiting(previous, event.view))
        queueMicrotask(() => resume.current(false))
        return
      }
      // Signed in again or removed: keep the files for an explicit Reconnect.
      if (event.view.resumable) retired.current = { token, ready: false }
      rememberRoute(event.view)
      // Hermes can assign a new chat ID before it begins transferring files.
      // Keep any later failure or uncertain receipt with the assigned chat.
      if (
        inFlight.current !== null &&
        activeKey.current === keyFor({ id: '', title: '' }, event.view.owner && {...event.view.owner, session:'new'}) &&
        event.view.session?.id
      ) {
        const key = keyFor(event.view.session, event.view.owner)
        saveDraft(key, readDraft(activeKey.current))
        saveDraft(activeKey.current, { text: '' })
        activeKey.current = key
      }
      if (operating.current === 'setting') carry(event.view)
      show((previous) => {
        if (!previous?.sessions || event.view.disconnected || event.view.scope !== previous.scope)
          return event.view
        return { ...event.view, sessions: previous.sessions, more: previous.more }
      })
    })
    backlog.current = []
    addLater([])
    outgoing.current = undefined
    keepFailed([])
    inFlight.current = null
    pending(undefined)
    openSide(false)
    use(undefined)
    answer(undefined)
    openPlus(undefined)
    search(undefined)
    openFile(undefined)
    share(false)
    pictures.current.clear()
    operating.current = null
    wait(false)
    const offered = firstLinkedRows(target.browse, true)
    if (!retained) reveal(!attempt && first && offered ? { target, rows: offered } : undefined)
    show(undefined)
    record(undefined)
    takes.current.clear()
    if (!retained) loadDraft()
    choose(!!target.directory)
    fail('')
    void (async () => {
      // A later attempt cannot reuse the offer the chat was first given.
      const offer = attempt && target.browse ? await renewAllGatewayOffer(target) : target
      if (current.current !== token) return
      grant.current = offer
      awaitingReply = true
      return peer.request({
        action: 'open',
        ...offer,
        ...(fresh && initialRoute.current.session ? { session: initialRoute.current.session } : {}),
        token,
        reading: { thoughts: !!readableThoughts },
      })
    })()
      .then(async (opened) => {
        awaitingReply = false
        if (interrupted || current.current !== token || !unchanged())
          return
        // Use the existing owner/scope-bound draft selection; never create a
        // session through the host window or infer an owner from its label.
        const value =
          fresh && initialRoute.current.fresh && opened?.writable && !opened.blocked
            ? await peer.request({
                action: 'select',
                fresh: true,
                token,
                scope: opened.scope,
                owner: opened.owner,
              })
            : opened
        if (current.current === token) {
          initializing = false
          // A successful open resolves the live alias. Its stored session may
          // have changed: select its own draft below, not the preview's.
          if (value && (!value.owner || value.blocked || value.disconnected || value.moved) && interruptOpening(value)) return
          rememberRoute(value)
          const key = keyFor(value?.session, value?.owner)
          if (value?.hq) restore(value)
          else if (key !== openingKey) loadDraft(key)
          openingKey = undefined
          reveal(undefined)
          show(value)
        }
      })
      .catch((err) => {
        if (interrupted || current.current !== token || !unchanged()) return
        // An IPC failure doesn't disprove the attested draft. Keep only the
        // local text for retry, never the opening rows or a send grant.
        if (confirmedDraft && openingKey && awaitingReply) reveal({ target, rows: [], draft: openingKey })
        else {
          if (openingKey) loadDraft()
          reveal(undefined)
        }
        if (errorText(err) !== 'Cancelled') fail(errorText(err))
      })
    return () => {
      closed = true
      stop()
      current.current = ''
      void peer.request({ action: 'close', token }).catch(() => {})
    }
  }, [target, attempt, draftKey, readableThoughts, fresh])
  const visibility = useHQ(
    (s) =>
      !s.gatewayOpen &&
      (embedded
        ? !!s.gatewayTabs?.presentation &&
          s.allGatewayTarget?.target === target &&
          !s.workspace &&
          !s.manage &&
          !s.noChat &&
          !s.sidebarOpen &&
          !s.modal
        : s.modal === 'linkedChat' && s.linkedTarget === target),
  )
  useEffect(() => {
    if (!embedded) return
    const key = JSON.stringify([target.id, target.profile])
    const selected = useHQ.getState().allGatewayTarget
    if (selected?.target !== target) return
    useHQ.setState((s) => ({
      allGatewayDrafts: { ...s.allGatewayDrafts, [key]: { row: selected.row, text: draft.text } },
    }))
  }, [embedded, target, draft.text])
  useEffect(() => {
    if (!embedded || !view) return
    const selected = useHQ.getState().allGatewayTarget
    if (
      selected?.target !== target ||
      (selected.session === view.session?.id && selected.title === view.session?.title && selected.usageProvider === view.model?.provider)
    )
      return
    useHQ.setState({
      allGatewayTarget: { ...selected, session: view.session?.id, title: view.session?.title, usageProvider: view.model?.provider },
    })
  }, [embedded, target, view?.session?.id, view?.session?.title, view?.model?.provider, !!view])
  const viewingThrough = Math.max(0, ...(view?.rows ?? []).map(row => row.time ?? 0))
  const viewingReply = String(view?.rows.length ?? 0) + ':' + (view?.rows.at(-1)?.id ?? '')
  useEffect(() => {
    const owner = view?.owner
    const session = owner?.session
    if (!visibility || choosing || view?.blocked || !view?.writable || !owner || !session) return
    const value = {
      profile: owner.bot,
      session,
      through: viewingThrough,
      reply: viewingReply,
      linked: { token: current.current, scope: view.scope, owner },
    }
    useHQ.setState({ linkedViewing: value })
    return () => {
      if (useHQ.getState().linkedViewing === value) useHQ.setState({ linkedViewing: undefined })
    }
  }, [
    visibility,
    viewingThrough,
    viewingReply,
    choosing,
    view?.blocked,
    view?.writable,
    view?.owner?.account,
    view?.owner?.generation,
    view?.owner?.bot,
    view?.owner?.session,
    view?.session?.id,
    view?.scope,
  ])
  // A send or an action finishes first; its result is never sent again.
  const directory = useHQ((s) =>
    embedded ? s.allGatewaySections?.find((item) => item.id === target.id) : undefined,
  )
  useEffect(() => {
    if (view?.moved && !busy && !sending) resume.current(false)
  }, [view?.moved, busy, sending, directory])
  const reconnect = () => {
    if (retired.current) resume.current(true)
    else retry((n) => n + 1)
  }
  const ticket = view?.approval?.ticket
  const jobs = useJobChoices(view?.approval?.card, ticket ?? '')
  useEffect(() => {
    review('')
    if (!ticket || choosing) return
    const timer = setTimeout(() => review(ticket), 500)
    return () => clearTimeout(timer)
  }, [ticket, choosing])
  const ready = !!view?.writable && !view.blocked && !choosing
  // Only local text editing is available until the new link grants authority.
  const composing = ready || (!view && !error && !choosing && opening?.target === target && !!opening.draft)
  // A reply names a message of the chat on screen.
  useEffect(() => replyTo(undefined), [view?.scope])
  const recordingHere =
    ready && recorder && recorder.token === current.current && recorder.scope === view.scope
  useLayoutEffect(() => {
    if (recorder && !recordingHere) record(undefined)
  }, [recorder, recordingHere])
  useLayoutEffect(() => {
    if (!composing || recorder) return
    const active = document.activeElement
    if (!active || active === document.body || active.matches('dialog, .dialog-close, .chat-title button'))
      input.current?.focus({ preventScroll: true })
  }, [composing, recorder, view?.scope])
  useLayoutEffect(() => {
    const field = input.current
    if (!field) return
    const before = (event: InputEvent) => {
      if (!event.isTrusted || ['historyUndo', 'historyRedo'].includes(event.inputType)) return
      const saved = readDraft(activeKey.current)
      if (field.value !== saved.text || !saved.quoteRanges?.length) return
      const start = field.selectionStart,
        end = field.selectionEnd
      const retained = saved.quoteRanges.filter((r) =>
        start === end ? start <= r.start || start >= r.end : end <= r.start || start >= r.end,
      )
      if (retained.length !== saved.quoteRanges.length)
        write(saved.text, saved.unconfirmed, undefined, retained)
    }
    field.addEventListener('beforeinput', before)
    return () => field.removeEventListener('beforeinput', before)
  }, [composing, choosing, view?.scope])
  function write(
    text: string,
    uncertain = !!text && draft.unconfirmed,
    links = kept.current,
    quoted?: QuoteRange[],
  ) {
    const saved = readDraft(activeKey.current)
    const quoteRanges = quoted ?? editQuoteRanges(latest.current, text, saved.quoteRanges)
    latest.current = text
    kept.current = links
    const next = { text, unconfirmed: uncertain, quoteRanges, ...(links?.length && { links }) }
    quoteHistory.current.set(text, quoteRanges)
    while (quoteHistory.current.size > 64)
      quoteHistory.current.delete(quoteHistory.current.keys().next().value!)
    edit(next)
    // Reloading while a receipt is outstanding must recover both messages
    // for review, never silently replay the first one.
    saveDraft(
      activeKey.current,
      own.current ? { text, ...(links?.length && { links }), quoteRanges, unsent: written() }
        : inFlight.current !== null && !managed.current
        ? { text: [inFlight.current, text].filter(Boolean).join('\n'), unconfirmed: true, ...(links?.length && { links }) }
        : next,
    )
  }
  /** Everything written to HQ's own Bot that has not arrived for sure. HQ knows each by its id, so none goes twice. */
  function written(): Written[] {
    return [...failed.current.map(({ reason: _, missing: _files, ...row }) => row), ...(outgoing.current ? [outgoing.current] : []), ...backlog.current]
  }
  function keepFailed(rows: Unsent[]) {
    failed.current = rows
    showUnsent(rows)
  }
  /** The words kept for the chat that opens now. */
  function restore(next?: LinkedView) {
    activeKey.current = keyFor(next?.session, next?.owner)
    own.current = !!next?.hq
    const saved = readDraft(activeKey.current)
    latest.current = saved.text
    kept.current = saved.links
    edit(saved)
    backlog.current = []
    addLater([])
    // Its files were only kept while the chat was open.
    keepFailed((saved.unsent ?? []).map((row) => ({ ...row, ...(row.files?.length && { missing: true }) })))
  }
  function keyFor(session?: LinkedView['session'], owner = view?.owner) {
    return owner ? linkedDraftKey(owner)
      : session ? draftKey + ':' + JSON.stringify(session.id) : draftKey
  }
  // A setting can start the chat. The words waiting for it go along, even if the setting itself is refused.
  function carry(next: LinkedView) {
    const moved = keyFor(next.session, next.owner)
    if (moved === activeKey.current) return
    saveDraft(moved, readDraft(activeKey.current))
    saveDraft(activeKey.current, { text: '' })
    activeKey.current = moved
  }
  async function act(request: LinkedAction, transfer?: string, dropped?: File[]) {
    // Stop reaches one of HQ's own Bots also while a message is on its way.
    if (operating.current || (inFlight.current !== null && !(view?.hq && request.action === 'stop'))) return
    const token = current.current
    operating.current = request.action
    wait(true)
    fail('')
    try {
      // Files without a path on disk, such as pasted data, travel with the request.
      const next = await (dropped
        ? window.hq.linkedAttach({ action: 'pick', scope: view?.scope, owner: view?.owner, token }, dropped)
        : peer.request({ ...request, scope: view?.scope, owner: view?.owner, token, ...(transfer && { transfer }) }))
      if (current.current !== token || !next) return
      if (request.action === 'select') {
        rememberRoute(next)
        openSide(false)
        restore(next)
        choose(false)
      }
      if (request.action === 'setting') carry(next)
      if (request.action === 'remove') takes.current.delete(request.file)
      const { read: _, ...rest } = next
      show(rest)
      return next
    } catch (err) {
      // These have their own place to say what went wrong.
      if (['memo', 'card', 'checkout', 'transcript', 'setting', 'rename'].includes(request.action)) throw err
      if (current.current === token) fail(errorText(err))
    } finally {
      if (current.current === token) {
        operating.current = null
        wait(false)
      }
    }
  }
  const look = useCallback(async (request: Extract<LinkedAction, { action: 'viewFile' | 'output' | 'models' | 'commands' }>, transfer?: string) => {
    const next = await peer.request({ ...request, ...place.current, token: current.current, ...(transfer && { transfer }) })
    if (!next?.read) throw Error(uiText('This link is no longer available.'))
    return next.read
  }, [])
  const place = useRef({ scope: view?.scope, owner: view?.owner })
  place.current = { scope: view?.scope, owner: view?.owner }
  useEffect(() => {
    const open = () => {
      const top = Array.from(document.querySelectorAll('dialog[open]')).at(-1)
      if (!top?.classList.contains('linked-chat')) return top?.querySelector<HTMLInputElement>('[data-page-find],input[type="search"]')?.focus()
      if (!choosing && view) search({ selection: '' })
    }
    window.addEventListener('hq.linked.find', open)
    return () => window.removeEventListener('hq.linked.find', open)
  }, [choosing, !view])
  const speaking = useRef(false)
  const read = (row: LinkedRow) => {
    stopSpeaking()
    if (playing === row.id) return play(undefined)
    play(row.id)
    speaking.current = true
    // The words stay on this device, and use its voice.
    void speak(row.text, '', true).catch(toast).finally(() => {
      speaking.current = false
      play((now) => (now === row.id ? undefined : now))
    })
  }
  useEffect(() => () => { if (speaking.current) stopSpeaking() }, [view?.scope])
  function insert(text: string) {
    if (!ready) return
    write(latest.current + (latest.current && !latest.current.endsWith('\n') ? '\n' : '') + text)
    requestAnimationFrame(() => {
      const box = input.current
      box?.focus()
      box?.setSelectionRange(box.value.length, box.value.length)
    })
  }
  const files = view?.attachments ?? []
  const memo = files.find((file) => file.memo)
  const memoDisabled = !ready || busy || !!sending || micBusy || !!memo || files.length >= maxChatFiles
  const managed = useRef(false)
  const canSend =
    ready &&
    !recorder &&
    !micBusy &&
    (view.hq || (!busy && !sending)) &&
    (!view?.running || view.canQueue) &&
    (!!draft.text.trim() || !!files.length || !!draft.links?.length)
  // Typed words, links and attachments go out with the memo, in one message. A command never does.
  const canSendMemo = ready && (!view?.running || !!view.hq) && !draft.text.trimStart().startsWith('/') && !draft.unconfirmed && !memo && files.length < maxChatFiles
  async function keepMemo(take: MemoClip, sendNow: boolean, stillHere: () => boolean, transcript?: string, transcribe?: boolean) {
    if (!recordingHere || !stillHere()) return
    const next = await act({ action: 'memo', data: take.data, wave: take.wave, typedTranscript: transcript, transcribe })
    const staged = next?.attachments?.find((file) => file.memo)
    if (!next || !staged || current.current !== recorder.token || next.scope !== recorder.scope) throw Error('The linked chat changed. Review the memo again.')
    takes.current.set(staged.id, take)
    if (!stillHere()) return
    record(undefined)
    if (sendNow && canSendMemo && !latest.current.trimStart().startsWith('/') && next.attachments?.length === files.length + 1) void send(next)
  }
  // `ready` words passed the slash check already. A `token` or an empty one marks a command for Hermes to expand.
  // `separate` words come from the quote bar; the draft and its files stay as they are.
  async function send(
    source = view,
    given?: { token?: string },
    separate?: string,
    generated?: QuoteRange[],
  ) {
    const inline = separate !== undefined
    const underway = inFlight.current !== null || !!operating.current
    if (!inline && view?.hq && source === view && canSend && underway && !commandInput(latest.current)) {
      const text = underQuote(replying, withLinks(latest.current, kept.current)).trim()
      if (!text) return
      sendNext({ id: crypto.randomUUID(), text, time: Date.now() })
      write('', false, [])
      if (replying) replyTo(undefined)
      input.current?.focus()
      return
    }
    if (
      (source === view && (inline ? !ready || !!recorder || micBusy || busy || !!sending : !canSend)) ||
      inFlight.current !== null ||
      operating.current ||
      !source?.writable ||
      source.blocked ||
      (source.running && !source.canQueue)
    )
      return
    const typed = inline ? undefined : commandInput(latest.current)
    if (!given && typed && (source.canCommand || typed.word === '/find') && source === view)
      return void run(latest.current.trim())
    const quote = given || inline ? undefined : replying
    return deliver(source, separate ?? underQuote(quote, withLinks(latest.current, kept.current)), quote, given, undefined, inline, generated)
  }
  function sendNext(row: Written) {
    backlog.current.push(row)
    addLater([...backlog.current])
  }
  async function deliver(source: LinkedView, text: string, quote?: typeof replying, given?: { token?: string }, follows?: Unsent, inline = false, generated?: QuoteRange[]) {
    const originalDraft = latest.current,
      originalRanges = readDraft(activeKey.current).quoteRanges ?? []
    const attachments = inline || follows ? [] : source.attachments ?? []
    if (!text.trim() && !attachments.length && !follows?.files?.length) return
    const memoId = follows ? follows.memoId : attachments.find((file) => file.memo)?.id
    const id = follows?.id ?? crypto.randomUUID()
    const message: Unsent = follows ?? { id, text, time: Date.now(), ...(attachments.length && { files: attachments.map((f) => f.name) }), ...(memoId && { memo: true, memoId }) }
    if (source.hq) {
      const { memoId: _, reason: _reason, missing: _missing, ...row } = message
      outgoing.current = row
    }
    // Spans point into the typed words; a reply quote above them moves them down.
    const shift = quote ? Math.max(0, text.indexOf(originalDraft)) : 0
    const quoteRanges = inline
      ? (generated ?? [])
      : originalRanges.map((r) => ({ ...r, start: r.start + shift, end: r.end + shift }))
    // Main owns the only recoverable copy for a bound Hermes send.
    managed.current = !source.hq && !!source.automatic && !given && !inline && !memoId && !draft.unconfirmed && !text.trimStart().startsWith('/')
    inFlight.current = text
    if (!inline && !follows) {
      input.current?.focus()
      write('', false, [])
    }
    // The quote bar's reply leaves the message box as it is. Saving now keeps both until delivery is confirmed.
    else write(latest.current, draft.unconfirmed)
    if (quote) replyTo(undefined)
    pending(writtenRow(message))
    fail('')
    const token = current.current
    const quoteId = crypto.randomUUID(),
      offset = text.length - text.trimStart().length
    rememberQuoteSources(
      quoteId,
      text.trim(),
      quoteRanges.map((r) => ({ ...r, start: r.start - offset, end: r.end - offset })),
      linkedQuoteRows(source.rows),
    )
    try {
      const next = await peer.request({
        action: 'send',
        automatic: managed.current,
        ...(source.hq && { id, ...(follows && { again: true }) }),
        token,
        scope: source.scope,
        owner: source.owner,
        ...(source.running && { queued: true }),
        text,
        quoteRanges,
        quoteId,
        memoId,
        ...(inline && { textOnly: true }),
        ...(given?.token !== undefined && {
          command: true,
          ...(given.token && { commandToken: given.token }),
        }),
      })
      if (current.current !== token) return
      if (memoId) takes.current.delete(memoId)
      inFlight.current = null
      outgoing.current = undefined
      const key = keyFor(next?.session, next?.owner)
      if (key !== activeKey.current) {
        saveDraft(activeKey.current, { text: '' })
        activeKey.current = key
      }
      show(next)
      write(
        latest.current,
        inline ? draft.unconfirmed : false,
        inline ? kept.current : undefined,
        inline ? editQuoteRanges(originalDraft, latest.current, originalRanges) : undefined,
      )
    } catch (err) {
      if (current.current !== token) return
      inFlight.current = null
      if (source.hq) {
        // It stays where it was written. The next ones don't wait for it.
        outgoing.current = undefined
        const reason = plainSending(errorText(err)).replace(unconfirmedDelivery, 'HQ couldn’t send this message.')
        keepFailed([...failed.current, { ...message, reason }])
        write(latest.current)
        toast(reason)
        return true
      }
      const reason = errorText(err)
      const uncertain = reason.includes(unconfirmedDelivery)
      const back = splitLinks(quote ? text.slice(quote.markdown.length).trimStart() : text)
      if (quote) replyTo((now) => now ?? quote)
      write([back.text, latest.current].filter(Boolean).join('\n'), uncertain || draft.unconfirmed, uniqueLinks([...back.links, ...(kept.current ?? [])]))
      if (!uncertain || !text) fail(reason)
    } finally {
      if (current.current === token) pending(undefined)
    }
    // Failures have returned the text to this owner's recoverable draft too.
    return true
  }
  useEffect(() => {
    if (!later.length || sending || busy || inFlight.current !== null || operating.current || !ready || !view?.hq) return
    const next = backlog.current.shift()
    addLater([...backlog.current])
    if (next) void deliver(view, next.text, undefined, undefined, next)
  }, [later, sending, busy, view, ready])
  useEffect(() => {
    // Nothing goes out of a chat that lost its connection or became read-only.
    if (!view?.hq || !view.blocked || sending || !later.length) return
    keepFailed([...failed.current, ...backlog.current.splice(0)])
    addLater([])
  }, [view?.hq, view?.blocked, sending, later])
  const forget = (row: Unsent) => {
    keepFailed(failed.current.filter((other) => other.id !== row.id))
    write(latest.current)
  }
  function sendAgain(row: Unsent) {
    if (!ready || row.missing) return
    sendNext({ ...row, reason: undefined } as Written)
    forget(row)
  }
  async function editUnsent(row: Unsent, back = true) {
    if (row.files?.length && !row.missing && !(await act({ action: 'unsent', id: row.id, edit: back }))) return
    forget(row)
    if (!back) return
    const { text, links } = splitLinks(row.text)
    write([text, latest.current].filter(Boolean).join('\n'), false, uniqueLinks([...links, ...(kept.current ?? [])]))
    input.current?.focus()
  }
  // Commands run in this linked chat. The ones that open something here use this window's own controls.
  async function run(text: string, reviewed = false) {
    const typed = commandInput(text)
    if (!typed || !ready || busy || sending) return
    const clear = () => write('', false, [])
    if (typed.word === '/find') {
      clear()
      return search({ selection: typed.arg })
    }
    if (files.length || kept.current?.length || replying) return toast('Send attachments and quoted replies separately from chat commands.')
    // Summarizing a long chat can take minutes.
    const slow = reviewed && /^\/compress(?:\s|$)|^\/compact(?:\s|$)/i.test(text)
    answer(slow ? { command: typed.word, text: uiText('Compressing…') } : undefined)
    const next = await act({ action: 'command', text, reviewed })
    if (slow) answer(undefined)
    const reply = next?.read?.reply
    if (!next || !reply) return
    const untouched = latest.current.trim() === text
    if (reviewed && !untouched && (reply.kind === 'prefill' || reply.kind === 'resend')) {
      // The turn is already gone. Its words must not get lost behind newer ones.
      toast(uiText('Chat rewound. Review the draft before sending.'))
      return write([reply.draft, latest.current].filter(Boolean).join('\n'))
    }
    if (reply.kind === 'output' && !untouched) return answer({ command: typed.word, text: reply.text })
    if (!untouched) return
    if (reply.kind === 'review') return answer({ command: text, plan: reply.plan })
    if (reply.kind === 'resend') {
      write(reply.draft)
      return void send(next, {})
    }
    if (reply.kind === 'message') return void send(next, { token: reply.token })
    if (reply.kind === 'prefill' || reply.kind === 'alias') {
      if (reply.kind === 'prefill' && reply.notice) toast(uiText(reply.notice))
      return write(reply.kind === 'prefill' ? reply.draft : reply.command)
    }
    if (reply.kind === 'output') {
      clear()
      return answer({ command: typed.word, text: reply.text })
    }
    const { name: local, arg } = reply
    if (local === 'help') return write('/')
    if (local === 'queue') {
      if (!arg.trim()) return toast('Write a message after /queue.')
      write(arg.trim())
      return void send(next, {})
    }
    if (local === 'title') {
      if (!next.canRename) return toast('Rename the Bot to change its main chat title.')
      if (!arg.trim()) {
        clear()
        return use('rename')
      }
      await act({ action: 'rename', title: arg.trim() }).then((done) => done && clear(), toast)
      return
    }
    clear()
    if (local === 'new') void act({ action: 'select', fresh: true })
    else if (local === 'resume') browse()
    else if (local === 'stop') void act({ action: 'stop' })
    else if (local === 'save') share(true)
    else if (local === 'btw') {
      if (arg.trim()) reading.side?.(arg)
      else openSide(true)
    } else {
      seek(local === 'model' ? arg.trim() : '')
      use('model')
    }
  }
  async function attach(read: () => Promise<{ id: string }[]>) {
    if (!ready || busy || sending || recorder) return
    try {
      const picked = await read()
      if (picked.length) await act({ action: 'attach', files: picked.map((file) => file.id) })
    } catch (error) {
      toast(error)
    }
  }
  const slash = useLinkedCommands({ draft: draft.text, enabled: ready && !!view?.canCommand && !recorder, scope: view?.scope + ' ' + view?.owner?.session, look, write, input })
  function suggest(text: string) {
    if (!ready || !firstPress(text)) return
    if (latest.current.trim() || draft.unconfirmed || files.length || draft.links?.length || replying || recorder || busy || sending) return insert(text)
    write(text)
    // The words are already in the message box, and stay there when this can't go yet.
    void send(view && { ...view })
  }
  const label = name + ' · ' + (view?.session?.title || 'Main chat')
  const source = gateway + ' · @' + target.profile
  const working = !!view?.running && !view.blocked
  const asks = !!view?.prompt || !!view?.approval
  const stopping = working && !view.hq && !(view.canQueue && canSend)
  const face = (size: number) => (
    <LinkedFace source={target.id} bot={{ ...bot, face: drawing }} size={size} working={working} />
  )
  const direct = !!target.directory && !view?.scope
  const browse = () => {
    choose(true)
    void act({ action: 'sessions' })
  }
  function close() {
    if (operating.current === 'select') return
    if (choosing && !direct) {
      choose(false)
      return
    }
    if (side) {
      openSide(false)
      return
    }
    if (inFlight.current === null && (!operating.current || operating.current === 'sessions')) modal()
  }
  const canAsk = !!view?.canSide && ready && !recorder
  const reading: LinkedReading = {
    name,
    look,
    answer: act,
    open: openFile,
    save: (file) => void follow(newTransfer(), (transfer) => act({ action: 'saveFile', file: file.id }, transfer), file.name),
    insert,
    reply: (row, selection) => {
      const quote = replyQuote(row.role, row.text, selection)
      if (!ready || !quote) return
      replyTo(quote)
      input.current?.focus({ preventScroll: true })
    },
    suggest,
    find: (selection) => search({ selection }),
    ...(canAsk && {
      side: (text: string) => {
        ask({ text: text.slice(0, sideLimit) })
        if (!side) void act({ action: 'side', request: { action: 'history' } })
        openSide(true)
      },
    }),
    read,
    ...(canReact && ready && { react: (row: string, emoji: string | null) => void act({ action: 'react', row, emoji }) }),
    playing,
    pictures: pictures.current,
    busy: busy || !!sending || !!recorder,
    writable: ready,
    waiting: view?.hq ? asks : !!view?.running || !!view?.queue?.length,
    canQueue: !!view?.canQueue && !(view.hq && asks),
  }
  const notices = (
    <>
      {view && (error || draft.unconfirmed) && (
        <div role={error ? 'alert' : 'status'} className={error ? 'error' : 'linked-status'}>
          {error || unconfirmedDelivery}{' '}
          {!error && <button className="link" onClick={() => write(latest.current, false, kept.current)}>{uiText('Dismiss')}</button>}
        </div>
      )}
      {!!view?.delivery?.length && (
        <div className="linked-status" role="status" data-peer-delivery>
          {view.delivery.map(({ticket, text, names, phase}) => {
            const action = (operation: 'cancel'|'edit'|'dismiss'|'retry', title: string) => (
              <button className="link" disabled={busy || !!sending} onClick={async () => {
                const next = await act({action:'delivery', ticket, operation})
                if (next && operation === 'edit') {
                  write([text, latest.current].filter(Boolean).join('\n'), draft.unconfirmed, kept.current)
                  input.current?.focus()
                }
              }}>{title}</button>
            )
            return <div key={ticket}>
              <div className="ellipsis">{[text,...names].filter(Boolean).join(' · ')}</div>
              {phase === 'unknown' ? <>{uiText('HQ couldn’t tell whether this arrived.')} {action('dismiss',uiText('Dismiss'))}</>
                : phase === 'checking' ? uiText('Confirming delivery…')
                : phase === 'sending' ? uiText('Sending…')
                : <>{phase === 'waiting' ? uiText('Waiting for connection') : phase === 'queued' ? uiText('Queued') : uiText('Not sent')}{' '}
                  {phase === 'exhausted' ? action('retry',uiText('Send again')) : action('edit',uiText('Edit'))}{' '}
                  {action('cancel',uiText('Cancel'))}</>}
            </div>
          })}
        </div>
      )}
      {view?.blocked && !(view.disconnected && view.delivery?.some(j=>['waiting','sending','checking'].includes(j.phase))) && (
        <div className="linked-status" role="status">
          {view.blocked}{' '}
          {view.disconnected && (
            <button className="link" disabled={!!sending} onClick={reconnect}>
              {uiText('Reconnect')}
            </button>
          )}
        </div>
      )}
    </>
  )
  const Shell = embedded ? EmbeddedChat : Dialog
  const quoteKey = keyFor(view?.session, view?.owner),
    quoteToken = current.current
  if (redacted) return redacted
  return (
    <Shell
      className={choosing ? 'linked-chat session-drawer' : 'linked-chat'}
      label={choosing && direct ? 'Chats with ' + name : label}
      onClose={close}
    >
      <div
        className="chat"
        ref={chat}
        onDrop={(e) => {
          if (choosing || !e.dataTransfer.files.length) return
          e.preventDefault()
          dropOver(false)
          const dropped = [...e.dataTransfer.files]
          void attach(() => Promise.all(dropped.map((file) => window.hq.dropped(file))))
        }}
        onDragOver={(e) => {
          if (choosing || !e.dataTransfer.types.includes('Files')) return
          e.preventDefault()
          if (ready) dropOver(true)
        }}
        onDragLeave={(e) => { if (!(e.relatedTarget instanceof Node) || !e.currentTarget.contains(e.relatedTarget)) dropOver(false) }}
      >
        {dropping && <div className="drop-overlay"><FilePlus2 size={38} /><h2>{uiText("Add files to")} {name}</h2></div>}
        {choosing ? (
          <LinkedDirectory
            name={name}
            source={source}
            face={face(faceSize.header)}
            view={view}
            busy={busy}
            error={error}
            back={direct ? undefined : close}
            reload={(more, search) => {
              if (!view || view.disconnected) reconnect()
              else void act({ action: 'sessions', more, search })
            }}
            select={(session) => void act({ action: 'select', session })}
            create={() => void act({ action: 'select', fresh: true })}
          />
        ) : (
          <>
            {embedded ? <PeerChatHeader target={target} bot={bot} gateway={gateway} view={view}
              busy={busy || !!sending || !!recorder} root={chat} face={face} act={act}
              find={() => search({ selection: '' })} rename={() => use('rename')} share={() => share(true)}
              history={browse} model={() => { seek(''); use('model') }} profilePage={page => openLinkedProfile(grant.current, page)}
              side={() => { openSide(true); void act({ action: 'side', request: { action: 'history' } }) }}/>
              : <><header className="chat-header">
              {view?.session && (
                <Button
                  icon={ArrowLeft}
                  className="head-left"
                  label={'Back to ' + name}
                  disabled={busy || !!sending || view.disconnected}
                  onClick={() => void act({ action: 'select' })}
                />
              )}
              <div className="chat-title">
                {face(faceSize.header)}
                <span className="chat-labels" role="heading" aria-level={2}>
                  <span className="chat-name ellipsis">
                    {view?.session ? (view.session.id ? view.session.title : uiText('New chat')) : name}
                    {embedded ? ' · ' + gateway : ''}
                  </span>
                  <small className="chat-subtitle">
                    {view?.session && <span className="chat-owner ellipsis">{name} ·</span>}
                    <span className="ellipsis">{source}</span>
                    {working && <span>· Working…</span>}
                  </small>
                </span>
                <button
                  aria-label={uiText("Chats")}
                  aria-description={label + ' · ' + source}
                  title={'Chats · ' + label + ' · ' + source}
                  disabled={!view || busy || !!sending || view.disconnected}
                  onClick={browse}
                >
                  <ChevronDown size={14} />
                </button>
              </div>
              <div className="head-right" role="group" aria-label={uiText("Bot controls")}>
                {view?.canSide && (
                  <Button
                    plain
                    icon={MessageSquareText}
                    label={uiText("Side Chat")}
                    disabled={busy || !!sending || !!recorder || !!view.disconnected}
                    onClick={() => {
                      openSide(!side)
                      if (!side) void act({ action: 'side', request: { action: 'history' } })
                    }}
                  />
                )}
                <Button
                  plain
                  icon={Ellipsis}
                  label={uiText("Chat actions")}
                  aria-haspopup="menu"
                  aria-expanded={!!menu}
                  disabled={!view || !view.rows.length}
                  onClick={(e) => (menu ? showMenu(undefined) : showMenu(anchor(e, false, true)))}
                />
                <Button
                  plain
                  icon={Pencil}
                  label={uiText("Edit Bot")}
                  title={'Edit Bot · ' + gateway}
                  aria-description={gateway}
                  disabled={!!recorder}
                  onClick={() => openLinkedProfile(grant.current, 'edit')}
                />
                <Button
                  plain
                  icon={Info}
                  label={uiText("Bot Info")}
                  title={'Bot Info · ' + gateway}
                  aria-description={gateway}
                  disabled={!!recorder}
                  onClick={() => openLinkedProfile(grant.current, 'info')}
                />
              </div>
            </header>
            <button
              className="session-edge"
              aria-label={uiText('Other chats with %@').replace('%@', () => name)}
              title={uiText('Other chats with %@').replace('%@', () => name)}
              disabled={!view || busy || !!sending || view.disconnected}
              onClick={browse}
            />
            {menu && (
              <Menu
                at={menu}
                close={() => showMenu(undefined)}
                items={[
                  { label: uiText("Find in chat"), icon: Search, action: () => search({ selection: '' }) },
                  ...(view?.canRename ? [{ label: uiText("Rename chat"), icon: Pencil, disabled: busy || !!sending, action: () => use('rename') }] : []),
                  { label: uiText("Export conversation…"), icon: Share, disabled: busy || !!sending || !!view?.disconnected, action: () => share(true) },
                ]}
              />
            )}</>}
            {view?.owner && (
              <LinkedSelectionQuote
                input={input}
                view={view}
                scope={JSON.stringify([
                  quoteToken,
                  view.scope,
                  view.owner,
                  !!view.disconnected,
                  !!view.blocked,
                  visibility,
                ])}
                commandSend={commandSend}
                blocked={
                  !ready ||
                  !visibility ||
                  !!recorder ||
                  micBusy ||
                  busy ||
                  !!sending ||
                  (!!view.running && !view.canQueue)
                }
                attachBlocked={!ready || !visibility || !!recorder || busy || !!sending}
                notice={fail}
                text={() => latest.current}
                write={write}
                send={(text, ranges) => send(view, undefined, text, ranges)}
                mark={(ranges) => {
                  const saved = readDraft(activeKey.current)
                  write(latest.current, saved.unconfirmed, undefined, [
                    ...(saved.quoteRanges ?? []),
                    ...ranges,
                  ])
                }}
                source={(message) => captureSource(linkedQuoteRows(view.rows), message)}
                attach={(files) => void act({ action: 'pick' }, undefined, files)}
                recover={(selection, reply) => {
                  const saved = readDraft(quoteKey),
                    text = appendSelectionQuote(saved.text, selection.text, reply)
                  const added = quoteCandidates(appendSelectionQuote(saved.text, selection.text))
                    .filter((q) => q.start >= saved.text.length)
                    .map(({ start, end }) => ({
                      start,
                      end,
                      source: captureSource(linkedQuoteRows(view.rows), selection.message),
                    }))
                  const quoteRanges = [...(saved.quoteRanges ?? []), ...added]
                  if (activeKey.current === quoteKey && current.current === quoteToken)
                    write(text, saved.unconfirmed, undefined, quoteRanges)
                  else saveDraft(quoteKey, { ...saved, text, quoteRanges })
                }}
              />
            )}
            <LinkedReadingContext.Provider value={reading}>
              <Conversation
                draftKey={draftKey}
                name={name}
                view={view}
                sending={sending}
              later={later}
              unsent={unsent.map((row) => ({
                row: writtenRow(row),
                actions: (
                  <NotSentActions
                    title={row.reason}
                    missing={!!row.missing}
                    readOnly={!ready}
                    retry={() => sendAgain(row)}
                    edit={() => void editUnsent(row).catch(toast)}
                    dismiss={() => void editUnsent(row, false).catch(toast)}
                  />
                ),
              }))}
                busy={busy || !!sending}
                find={find}
                closeFind={() => {
                  search(undefined)
                  input.current?.focus({ preventScroll: true })
                }}
                earlier={
                  view?.earlier && !view.disconnected
                    ? async () => (await act({ action: 'earlier' })) || undefined
                    : undefined
                }
                retry={() => void act({ action: 'retryReply' })}
                empty={
                  !view && !error && embedded && target.browse && !fresh && !target.session && !target.directory ? (
                    <OpeningHistory formatted rows={opening?.target === target ? opening.rows : undefined} />
                  ) : !view ? (
                    <Feedback
                      loading={!error}
                      error={error || undefined}
                      reload={() => retry((n) => n + 1)}
                    />
                  ) : (
                    !view.blocked &&
                    !working &&
                    !hideChatIntro && (
                      <div className="empty-state intro">
                        {face(84)}
                        <h1>{name}</h1>
                        <p>{uiText('What can I help you with?')}</p>
                      </div>
                    )
                  )
                }
              >
                {view && (
                  <LinkedControls
                    key={view.scope ?? 'main'}
                    view={view}
                    busy={busy || !!sending}
                    side={side}
                    closeSide={() => openSide(false)}
                    asked={asked}
                    act={act}
                  />
                )}
                {view?.approval && (
                  <section className="linked-approval" aria-label={uiText('Review approval')}>
                    <strong>
                      {scheduleTitle(view.approval.card) ? uiText(view.approval.title) : view.approval.title}
                    </strong>
                    <ApprovalFacts card={view.approval.card} />
                    {view.approval.detail && <pre>{view.approval.detail}</pre>}
                    <ApprovalWhy card={view.approval.card} />
                    <JobChoices choices={jobs} disabled={busy || !!sending} />
                    <div className="linked-actions">
                      {view.approval.choices.map((value) => (
                        <button
                          className="secondary"
                          key={value}
                          disabled={
                            busy || !!sending || ticket !== reviewed || (jobs.none && value !== 'deny')
                          }
                          onClick={() =>
                            void act({
                              action: 'answer',
                              ticket: view.approval!.ticket,
                              value,
                              ...(jobs.include && value !== 'deny' ? { include: jobs.include } : {}),
                            })
                          }
                        >
                          {value === 'once' ? uiText('Allow once') : uiText('Deny')}
                        </button>
                      ))}
                    </div>
                  </section>
                )}
                {notices}
                <div className={'composer' + (size.expanded ? ' expanded' : '')}>
                  {size.expanded && size.grip}
                  {replying && (
                    <div className="quote-preview">
                      <span className="ellipsis">
                        <strong>
                          {uiText('Replying to %@').replace('%@', () =>
                            replying.user ? uiText('You') : name,
                          )}
                        </strong>{' '}
                        {replying.excerpt}
                      </span>
                      <Button
                        plain
                        icon={X}
                        label={uiText('Cancel reply')}
                        onClick={() => {
                          replyTo(undefined)
                          input.current?.focus({ preventScroll: true })
                        }}
                      />
                    </div>
                  )}
                  {view && (!!files.length || !!draft.links?.length) && !sending && (
                    <div className="attachment-tray">
                      {draft.links?.map((url) => (
                        <DraftLink
                          key={url}
                          url={url}
                          remove={() =>
                            write(
                              latest.current,
                              undefined,
                              kept.current?.filter((link) => link !== url),
                            )
                          }
                        />
                      ))}
                      {files.map((file) => {
                        const take = file.memo && takes.current.get(file.id)
                        const remove = () => void act({ action: 'remove', file: file.id })
                        return take ? (
                          <MemoPlayer key={file.id} take={take} remove={busy ? undefined : remove} />
                        ) : (
                          <div className="file-chip" key={file.id}>
                            <File size={18} />
                            <strong title={file.name}>{file.name}</strong>
                            {file.upload && (
                              <small role="status">
                                {file.upload === 'waiting'
                                  ? uiText('Waiting')
                                  : uiText('Uploading %@%').replace('%@', () => String(file.percent ?? 0))}
                              </small>
                            )}
                            <Button
                              plain
                              label={'Remove ' + file.name}
                              icon={X}
                              size={14}
                              disabled={busy}
                              onClick={remove}
                            />
                          </div>
                        )
                      })}
                    </div>
                  )}
                  {slash.list}
                  {ready && view?.speechSetup && (!view.speech || view.speech.choice === 'off') && (
                    <p className="settings-note">
                      <span id="linked-speech-setup-reason">
                        {uiText('Choose how speech becomes text first.')}
                      </span>{' '}
                      <button
                        className="link"
                        aria-describedby="linked-speech-setup-reason"
                        onClick={() => void act({ action: 'speechSettings' })}
                      >
                        {uiText('Set up voice input')}
                      </button>
                    </p>
                  )}
                  <div className="compose-bar">
                    <Button
                      icon={Plus}
                      size={20}
                      label={uiText('Composer actions')}
                      aria-haspopup="menu"
                      aria-expanded={!!plus}
                      disabled={!ready || !!sending}
                      onClick={(e) => openPlus(plus ? undefined : anchor(e, true))}
                    />
                    <Button
                      plain
                      icon={Paperclip}
                      label={uiText('Attach files')}
                      disabled={!ready || busy || !!sending}
                      onClick={() => void act({ action: 'pick' })}
                    />
                    <textarea
                      id="linked-composer"
                      ref={input}
                      rows={1}
                      spellCheck={spellcheck}
                      value={draft.text}
                      aria-label={'Message ' + name}
                      placeholder={view?.hq && asks ? uiText('Write a reply') : 'Message ' + name}
                      disabled={!composing}
                      {...slash.aria}
                      onPaste={(e) => {
                        const pasted = Array.from(e.clipboardData.files)
                        if (!pasted.length || pictureOfText(e.clipboardData, pasted)) return
                        e.preventDefault()
                        if (!ready) return
                        void attach(() =>
                          Promise.all(
                            pasted.map(async (file) =>
                              window.hq.call('stage', {
                                name: file.name || 'Pasted image.png',
                                mime: file.type,
                                data: await file.arrayBuffer(),
                              }),
                            ),
                          ),
                        )
                      }}
                      onChange={(e) => {
                        const history = ['historyUndo', 'historyRedo'].includes(
                          (e.nativeEvent as InputEvent).inputType,
                        )
                        write(
                          e.target.value,
                          undefined,
                          undefined,
                          history ? quoteHistory.current.get(e.target.value) : undefined,
                        )
                      }}
                      onKeyDown={(e) => {
                        if (e.nativeEvent.isComposing) return
                        if (slash.keyDown(e)) return
                        if (e.key === 'Escape' && replying) {
                          e.preventDefault()
                          e.stopPropagation()
                          return replyTo(undefined)
                        }
                        if (e.key === 'Escape' && size.expanded) {
                          e.preventDefault()
                          size.toggle()
                        }
                        if (
                          e.key === 'Enter' &&
                          !e.shiftKey &&
                          !e.altKey &&
                          (!commandSend || e.metaKey || e.ctrlKey)
                        ) {
                          e.preventDefault()
                          void send()
                        }
                      }}
                    />
                    {size.offer && ready && (
                      <Button
                        plain
                        label={size.expanded ? uiText('Collapse draft') : uiText('Expand draft')}
                        icon={size.expanded ? Minimize2 : Maximize2}
                        size={15}
                        onMouseDown={(e) => e.preventDefault()}
                        aria-expanded={size.expanded}
                        aria-controls="linked-composer"
                        onClick={size.toggle}
                      />
                    )}
                    {view && (
                      <LinkedDictation
                        start={dictate}
                        view={view}
                        token={current.current}
                        ready={ready && visibility && !busy && !sending && !recorder}
                        append={(text) => {
                          write([latest.current, text].filter(Boolean).join(' '))
                          input.current?.focus()
                        }}
                      />
                    )}
                    {speech && memoMic && toolbarMic && !recording && <Button
                      icon={Mic}
                      label={uiText('Record voice memo')}
                      className="mic"
                      size={16}
                      disabled={memoDisabled}
                      onPointerDown={(e) => {
                        pressed.current = startsHold(e) && !e.currentTarget.disabled
                        if (!pressed.current) return
                        offerHold(new MicHold(e, window), activeKey.current)
                        record({ token: current.current, scope: view?.scope })
                      }}
                      onClick={(e) => {
                        if (e.detail && pressed.current) return
                        record({ token: current.current, scope: view?.scope })
                      }}
                    />}
                    {working && view.hq && (
                      <Button icon={Square} size={13} className="stop" label={uiText('Stop reply')} onClick={() => void act({ action: 'stop' })} />
                    )}
                    <Button
                      icon={stopping ? Square : ArrowUp}
                      size={20}
                      className="send"
                      disabled={stopping ? busy || !!sending || !view?.writable : !canSend}
                      label={
                        stopping
                          ? uiText('Stop reply')
                          : working && !view?.hq
                            ? uiText('Queue message')
                            : uiText('Send message')
                      }
                      onClick={() => (stopping ? void act({ action: 'stop' }) : void send())}
                    />
                  </div>
                </div>
              </Conversation>
              {plus && (
                <Menu
                  at={plus}
                  close={() => openPlus(undefined)}
                  items={menuGroups(
                    [
                      ...(hasCamera
                        ? [
                            {
                              label: uiText('Camera'),
                              icon: Camera,
                              disabled: busy,
                              action: () => use('camera'),
                            },
                          ]
                        : []),
                      ...(speech && (!toolbarMic || memoMic)
                        ? [{ label: uiText('Start voice input'), icon: Mic,
                            disabled: !ready || !visibility || busy || !!sending || !!recorder || recording,
                            action: () => dictate.current?.() }]
                        : []),
                      { label: uiText('Voice memo'), icon: Mic, disabled: memoDisabled,
                        action: () => record({ token: current.current, scope: view?.scope }) },
                      {
                        label: uiText('Add files'),
                        icon: Paperclip,
                        disabled: busy,
                        action: () => void act({ action: 'pick' }),
                      },
                      { label: uiText('Add link…'), icon: Link2, action: () => use('link') },
                    ],
                    [
                      ...(view?.model
                        ? [
                            {
                              label: uiText('Model'),
                              icon: Cpu,
                              hint: view.model.effort,
                              action: () => {
                                seek('')
                                use('model')
                              },
                            },
                          ]
                        : []),
                      ...(view?.canCommand
                        ? [
                            {
                              label: uiText('Chat commands'),
                              icon: Terminal,
                              hint: '/',
                              disabled: !!draft.text,
                              action: () => {
                                write('/')
                                input.current?.focus()
                              },
                            },
                          ]
                        : []),
                      {
                        label: uiText('Prompt library'),
                        icon: MessageSquareText,
                        disabled: !savedPrompts(insert).length,
                        sub: savedPrompts(insert),
                      },
                    ],
                  )}
                />
              )}
              {tool === 'model' && view && (
                <LinkedModel
                  name={name}
                  view={view}
                  wanted={wantedModel}
                  act={act}
                  look={look}
                  close={() => use(undefined)}
                />
              )}
              {tool === 'rename' && view?.session && (
                <LinkedRename title={view.session.title} act={act} close={() => use(undefined)} />
              )}
              {tool === 'camera' && (
                <CameraSheet
                  close={() => {
                    use(undefined)
                    input.current?.focus()
                  }}
                  add={(photo) => attach(async () => [photo])}
                />
              )}
              {tool === 'link' && (
                <AddLink
                  chatKey=""
                  close={() => {
                    use(undefined)
                    input.current?.focus()
                  }}
                  add={(url) => write(latest.current, undefined, uniqueLinks([...(kept.current ?? []), url]))}
                />
              )}
              {result && (
                <LinkedResultDialog
                  result={result}
                  close={() => answer(undefined)}
                  run={() => void run(result.command, true)}
                />
              )}
              {file && <LinkedFileViewer key={file.id} file={file} close={() => openFile(undefined)} />}
            </LinkedReadingContext.Provider>
            {exporting && (
              <LinkedExport name={name} title={view?.session?.title || uiText("Current chat")} act={act} close={() => share(false)} />
            )}
          </>
        )}
        {recordingHere && (
          <VoiceMemo
            linked={{
              target: grant.current,
              ...(embedded && { embedded: target }),
              label: name + ' · ' + gateway + ' · ' + (view.session?.title || 'Main chat'),
              canSend: canSendMemo,
              together: !!draft.text.trim() || !!files.length || !!draft.links?.length,
              draftKey: activeKey.current,
              canTranscribe: !!view?.canTranscribe,
              keep: keepMemo,
              close: () => record(undefined),
            }}
          />
        )}
      </div>
    </Shell>
  )
}
function EmbeddedChat({
  children,
  label,
  className,
  onClose,
}: {
  children: ReactNode
  label: string
  className?: string
  onClose: () => void
}) {
  return (
    <section
      className={'all-gateway-chat ' + (className || '')}
      aria-label={label}
      onKeyDown={(event) => {
        if (event.key === 'Escape' && className?.includes('session-drawer')) {
          event.preventDefault()
          event.stopPropagation()
          onClose()
        }
      }}
    >
      {children}
    </section>
  )
}

type Unsent = Written & { reason?: string; missing?: boolean; memoId?: string }
/** A written message as the chat shows it. */
const writtenRow = ({ id, text, time, files, memo }: Written): LinkedRow => ({
  role: 'user',
  text: text.trim() || (memo ? memoFallback : ''),
  time,
  isVoiceMemo: !!memo,
  sent: id,
  ...(files?.length && !memo && { files: files.map((name, i) => ({ id: id + ':' + i, name })) }),
})
const follows = (row: LinkedRow, last: LinkedRow, failed: boolean) =>
  !failed && last.role === 'user' && !last.reactions?.length && !!row.time && !!last.time &&
  row.time >= last.time && row.time - last.time < 5 * 60 * 1000

// Only the presentation is shared with ChatPane. Never mount the ordinary
// Composer, Bubble or FileChip with a linked profile in the active window. Every
// action in a message goes through LinkedReading, to the Bot's own gateway.
function Conversation({
  draftKey,
  name,
  view,
  sending,
  later,
  unsent,
  busy,
  find,
  closeFind,
  earlier,
  retry,
  empty,
  children,
}: {
  draftKey: string
  name: string
  view?: LinkedView
  sending?: LinkedRow
  later: Written[]
  unsent: { row: LinkedRow; actions: ReactNode }[]
  busy: boolean
  find?: { selection: string }
  closeFind: () => void
  earlier?: () => Promise<LinkedView | void>
  retry: () => void
  empty: ReactNode
  children: ReactNode
}) {
  const log = useRef<HTMLDivElement>(null)
  const { scroll, jump } = useTranscriptScroll(draftKey, view?.session?.id)
  const rows = view?.rows ?? []
  const groups: { id: string; shown?: string; join: boolean; row: LinkedRow; actions?: ReactNode }[] =
    rows.map((row, index) => ({ id: row.id ?? row.key ?? String(index), shown: row.sent, join: !!row.joined, row }))
  const history = useMemo(() => (view?.rows ?? []).flatMap((row) => row.cards?.flatMap(({ card }) => card ?? []) ?? []), [view?.rows])
  // The saved message can arrive just before its receipt. It is still one bubble.
  for (const { row, actions } of unsent)
    if (!rows.some((saved) => saved.sent === row.sent)) {
      const next = groups.findIndex((other) => !!other.row.time && other.row.time > row.time!)
      groups.splice(next < 0 ? groups.length : next, 0, { id: row.sent!, shown: row.sent, join: false, row, actions })
    }
  for (const row of [...(sending ? [sending] : []), ...later.map(writtenRow)])
    if (!row.sent || !rows.some((saved) => saved.sent === row.sent)) {
      // It stands as close to the one before it as it will once it is saved.
      const last = groups.at(-1)
      const join = !!view?.hq && !!last && follows(row, last.row, !!last.actions)
      groups.push({ id: row.sent ?? 'sending', shown: row.sent, join, row: join ? { ...row, joined: true } : row })
    }
  useLayoutEffect(() => {
    if (sending && log.current) scroll.bottom(log.current)
  }, [sending, later.length, scroll])
  // Tab can reach the jump button before scrolling the last bubble into view
  // has settled. Removing a focused button drops focus onto document.body.
  const [jumpFocused, setJumpFocused] = useState(false)
  // A quote jump reads the newest view of this one conversation.
  const latest = useRef({ view, draftKey, earlier })
  latest.current = { view, draftKey, earlier }
  const [quoted, showQuoted] = useState<string>()
  const quoteId = (row: LinkedRow, index: number) => row.key ?? String(index)
  const quoteJump =
    (row: string, saved?: string): QuoteJump =>
    ({ element, index, text, status }) => {
      const session = view?.session?.id
      const shown = () =>
        latest.current.draftKey === draftKey && latest.current.view?.session?.id === session
          ? latest.current.view
          : undefined
      void jumpToQuote({
        quote: element,
        row,
        text,
        status,
        source: quoteSource(saved, index),
        chat: {
          rows: () => {
            const now = shown()
            return now && linkedQuoteRows(now.rows)
          },
          more: () => !!shown()?.earlier,
          // The loaded view is readable before React has drawn it.
          older: async () => {
            const next = await latest.current.earlier?.()
            if (next) latest.current.view = next
          },
          // A folded member's ID starts with its group's.
          reveal: (id) => {
            const owner = id.startsWith('[') ? String(JSON.parse(id)[0]) : id
            // Read the newest rows: an older page can arrive before React has drawn it.
            const at = latest.current.view?.rows.find((r, i) => quoteId(r, i) === owner)
            showQuoted(at?.id ?? owner)
          },
        },
      })
    }
  return (
    <>
      {find && (
        <ChatFind
          request={find}
          scroll={scroll}
          earlier={earlier && (async () => void (await earlier()))}
          paging={busy}
          onClose={closeFind}
        />
      )}
      <div
        className="transcript"
        ref={log}
        tabIndex={0}
        role="log"
        aria-label={'Conversation with ' + name}
        aria-live="off"
        onClickCapture={(e) => {
          if ((e.target as Element).closest('.compact-quote')) scroll.pause(e.currentTarget)
        }}
      >
        <div className="transcript-inner">
          {earlier && (
            <button className="earlier" aria-label={uiText("Load earlier messages")} disabled={busy} onClick={() => void earlier()}>
              {busy ? <Spinner /> : uiText("Load earlier messages")}
            </button>
          )}
          {!groups.length && empty}
          <HistoryWindow
            groups={groups}
            scroll={scroll}
            find={!!find}
            onEarlier={earlier && !busy ? () => void earlier() : undefined}
            target={quoted}
          >
            {(index) => (<>
              <LinkedBubble
                mid={quoteId(groups[index].row, index)}
                quoteJump={quoteJump}
                row={groups[index].row}
                history={history}
                disabled={busy || !!sending}
                retry={retry}
              />
              {groups[index].actions}
            </>)}
          </HistoryWindow>
          {(sending || view?.running) && !view?.blocked && !rows.some((r) => r.streaming) && (
            <div className="working-indicator" role="status">
              <TypingContent name={name} label={sending && !view?.hq ? uiText("Sending…") : undefined} />
            </div>
          )}
        </div>
      </div>
      <div className="composer-dock">
        {(jump || jumpFocused) && (
          <Button
            className="jump"
            icon={ArrowDown}
            label={uiText("Scroll to bottom")}
            size={16}
            onFocus={() => setJumpFocused(true)}
            onBlur={() => setJumpFocused(false)}
            onClick={(event) => {
              if (!log.current) return
              if (document.activeElement === event.currentTarget) log.current.focus({ preventScroll: true })
              scroll.bottom(log.current)
            }}
          />
        )}
        <div className="composer-container">{children}</div>
      </div>
    </>
  )
}

function LinkedControls({
  view,
  busy,
  side,
  closeSide,
  asked,
  act,
}: {
  view: LinkedView
  busy: boolean
  side: boolean
  closeSide: () => void
  asked?: { text: string }
  act: LinkedAct
}) {
  const [edit, change] = useState<{ ticket: string; text: string }>()
  const [question, ask] = useState('')
  useEffect(() => { if (asked) ask(asked.text) }, [asked])
  const [confirm, review] = useState('')
  const prompt = view.prompt
  if (prompt) return <LinkedQuestion key={prompt.ticket} prompt={prompt} busy={busy} act={act} />
  if (view.approval) return null
  const state = view.side
  if (side && view.canSide)
    return (
      <section className="linked-approval" aria-label={uiText("Side Chat")}>
        <div className="linked-actions">
          <strong>{uiText("Side Chat")}</strong>
          <button className="link" onClick={closeSide}>
            {uiText("Close")}
          </button>
          <button
            className="link"
            disabled={busy}
            onClick={() => void act({ action: 'side', request: { action: 'history' } })}
          >
            {uiText("Refresh")}
          </button>
          {state?.canClear && view.writable && (
            <button
              className="link"
              disabled={busy}
              onClick={() => {
                if (confirm === state.revision) {
                  review('')
                  void act({ action: 'side', request: { action: 'clear', revision: state.revision } })
                } else {
                  review(state.revision)
                }
              }}
            >
              {confirm === state.revision ? 'Confirm clear' : uiText("Clear Side Chat")}
            </button>
          )}
        </div>
        {state?.notice && <p>{state.notice}</p>}
        {state?.turns.map((turn) => (
          <div key={turn.id}>
            <strong>{turn.question}</strong>
            <pre>{turn.answer || turn.error}</pre>
            {turn.error && state.canAsk && view.writable && (
              <button
                disabled={busy}
                className="link"
                onClick={() => void act({ action: 'side', request: { action: 'retry', id: turn.id } })}
              >
                {uiText("Retry")}
              </button>
            )}
          </div>
        ))}
        {state?.canAsk && view.writable && (
          <form
            className="linked-actions"
            onSubmit={(e) => {
              e.preventDefault()
              if (!busy && question.trim())
                void act({ action: 'side', request: { action: 'ask', question } }).then((next) => {
                  if (next) ask('')
                })
            }}
          >
            <input
              className="field"
              aria-label={uiText("Side question")}
              maxLength={sideLimit}
              disabled={busy}
              value={question}
              onChange={(e) => ask(e.target.value)}
            />
            <button className="secondary" disabled={busy || !question.trim()}>
              {uiText("Ask")}
            </button>
          </form>
        )}
      </section>
    )
  if (!view.queue?.length) return null
  return (
    <div className="queue">
      <QueueRows paused={!!view.held} running={view.running} busy={busy} editing={!!edit}
        resume={view.held && view.canQueue ? () => void act({ action: 'queue', ticket: view.queue![0].ticket, operation: 'resume' }) : undefined}>
      {view.queue.map((row) => {
        const ticket = row.ticket
        const run = (operation: 'cancel' | 'steer' | 'replace', text?: string) =>
          act({ action: 'queue', ticket, operation, text })
        return (
          <div key={ticket}>
            {edit?.ticket === ticket && row.edit ? (
              <form
                className="queued-edit"
                onSubmit={(e) => {
                  e.preventDefault()
                  void run('replace', edit.text).then((next) => {
                    if (next) change(undefined)
                  })
                }}
              >
                <textarea
                  className="field"
                  aria-label={uiText("Queued message")}
                  disabled={busy}
                  value={edit.text}
                  onChange={(e) => change({ ticket, text: e.target.value })}
                />
                <small>{uiText("Saving moves this message to the end of the queue.")}</small>
                <button type="button" disabled={busy} onClick={() => change(undefined)}>
                  {uiText("Cancel")}
                </button>
                <button disabled={busy || !edit.text.trim() || edit.text.trim() === row.text}>{uiText("Save")}</button>
              </form>
            ) : (
              <>
                <span className="ellipsis">{row.text}<small> · {uiText("Received by Hermes")}</small></span>
                {row.edit && (
                  <Button
                    plain
                    icon={Pencil}
                    label={uiText("Edit queued message")}
                    disabled={busy}
                    onClick={() => change({ ticket, text: row.text })}
                  />
                )}
                {row.steer && (
                  <button disabled={busy} onClick={() => void run('steer')}>
                    {uiText("Send now")}
                  </button>
                )}
                {row.cancel && (
                  <Button
                    plain
                    icon={X}
                    label={uiText("Cancel queued message")}
                    disabled={busy}
                    onClick={() => void run('cancel')}
                  />
                )}
              </>
            )}
          </div>
        )
      })}
      </QueueRows>
    </div>
  )
}

function LinkedQuestion({
  prompt,
  busy,
  act,
}: {
  prompt: NonNullable<LinkedView['prompt']>
  busy: boolean
  act: LinkedAct
}) {
  const { ticket, items, type } = prompt
  const [folded, fold] = useState(prompt.minimized)
  const [values, change] = useState(items.map(() => ''))
  const [picked, pick] = useState(items.map((): string[] => []))
  const answers = items.map((item, i) =>
    item.multi
      ? JSON.stringify([...picked[i], ...(values[i].trim() ? [values[i].trim()] : [])])
      : values[i].trim(),
  )
  if (folded)
    return (
      <button className="link" onClick={() => fold(false)}>
        {uiText("Review question")}
      </button>
    )
  return (
    <section className="linked-approval" aria-label={uiText("Review request")}>
      {prompt.detail && (type === 'clarify' ? <QuestionContext text={prompt.detail} inert/> : <pre>{prompt.detail}</pre>)}
      {type === 'clarify' ? (
        <>
          {items.map((item, i) => {
            const {context,title}=questionParts(item.question)
            return <div key={i}>
              {context && <QuestionContext text={context} inert/>}
            <fieldset disabled={busy || item.locked}>
              <legend>{title}</legend>
              {item.locked ? (
                <small>{uiText("Answered")}</small>
              ) : (
                <>
                  <div className="linked-actions">
                    {item.choices?.map((choice, j) => {
                      const value = bareChoice(choice)
                      const selected = item.multi ? picked[i].includes(value) : values[i] === value
                      return (
                        <button
                          key={j}
                          className={selected ? 'primary' : 'secondary'}
                          aria-pressed={selected}
                          onClick={() => {
                            if (item.multi)
                              pick(
                                picked.with(
                                  i,
                                  selected ? picked[i].filter((v) => v !== value) : [...picked[i], value],
                                ),
                              )
                            else change(values.with(i, selected ? '' : value))
                          }}
                        >
                          {choice}
                        </button>
                      )
                    })}
                  </div>
                  <input
                    className="field"
                    aria-label={'Answer ' + (i + 1)}
                    value={values[i]}
                    onChange={(e) => change(values.with(i, e.target.value))}
                  />
                </>
              )}
            </fieldset>
            </div>
          })}
          <div className="linked-actions">
            <button
              disabled={
                busy || !items.every((item, i) => item.locked || picked[i].length || values[i].trim())
              }
              className="primary"
              onClick={() => void act({ action: 'clarify', ticket, answers })}
            >
              {uiText("Submit")}
            </button>
            {!items.some((item, i) => item.locked || picked[i].length || values[i].trim()) && (
              <button
                disabled={busy}
                className="link"
                onClick={() => void act({ action: 'clarify', ticket, explain: true })}
              >
                {uiText("Ask for context")}
              </button>
            )}
            <DismissQuestion disabled={busy} onDismiss={() => void act({ action: 'clarify', ticket, dismiss: true })}
              confirm={items.length > 1 && items.some((item, i) => item.locked || picked[i].length || values[i].trim())} />
            <button className="link" onClick={() => fold(true)}>
              Minimize
            </button>
          </div>
        </>
      ) : (
        <>
          <strong>{prompt.title}</strong>
          <div className="linked-actions">
            <button
              className="secondary"
              disabled={busy}
              onClick={() => void act({ action: 'protected', ticket })}
            >
              {computerWords(type === 'sudo' ? 'Enter administrator password on Mac…' : 'Enter securely on Mac…')}
            </button>
            <button
              className="link"
              disabled={busy}
              onClick={() => void act({ action: 'protected', ticket, decline: true })}
            >
              Don’t send
            </button>
          </div>
        </>
      )}
    </section>
  )
}
