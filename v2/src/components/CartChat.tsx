import { useCallback, useEffect, useMemo, useRef, useState, useSyncExternalStore } from 'react'
import { ChevronRight, ShoppingCart } from 'lucide-react'
import { get, openInspectorTab, useHQ, type State } from '../store'
import { gatewayScope } from '../sessionReads'
import {
  displayIdle,
  offVisibilityChange,
  onVisibilityChange,
  resumedInteraction,
  windowHidden,
} from '../windowVisibility'
import type { ReviewThread } from '../cardReview'
import type { Thread } from '../shared/types'
import { canOpenWork } from '../shared/availability'
import {
  cartMoney,
  cartSubtotal,
  type CartBoard,
  type CartLine,
  type CartRequest,
  type ShoppingCart as Cart,
} from '../shared/carts'
import { errorWords } from '../shared/errorWords'
import { errorText } from '../shared/identity'
import { uiText } from '../shared/localization'
import { Dialog } from './ui'
import './carts.css'

type Request = Exclude<CartRequest, { action: 'list' }>
type Change<T> = T extends unknown ? Omit<T, 'profile' | 'revision'> : never
type View = { board?: CartBoard; busy: boolean; error?: string }
const empty: View = { busy: false }

function available(s: State, profile: string) {
  if (s.status !== 'online' || !canOpenWork(s.host, 'carts')) return false
  const bot = s.bots.find((b) => b.id === profile)
  return !!bot && !bot.members && !bot.gatewayReadOnly && !bot.hidden
}

// All visible product cards, the summary and its inspector share one subscription.
// A board belongs exclusively to this gateway account and Bot, even across tab switches.
function createFeed(key: string, owner: string, profile: string) {
  const listeners = new Set<() => void>()
  let view = empty
  let reading = false
  let ticket = 0
  const active = () => {
    const s = get()
    return listeners.size > 0 && owner === gatewayScope(s.host, s.gatewayTabs?.id) && available(s, profile)
  }
  function publish(next: View) {
    view = next
    listeners.forEach((listener) => listener())
  }
  async function refresh() {
    if (reading || view.busy || !active() || windowHidden()) return
    const read = ++ticket
    reading = true
    try {
      const board = await window.hq.call('carts', { action: 'list', profile })
      if (ticket === read && active() && (view.error || board.revision !== view.board?.revision))
        publish({ board, busy: false })
    } catch (e) {
      if (ticket === read && active()) publish({ ...view, error: errorWords(errorText(e)) })
    } finally {
      if (ticket === read) reading = false
    }
  }
  async function write(change: Change<Request>, revision: number) {
    if (!active() || view.busy || view.board?.revision !== revision || view.error)
      throw Error(uiText('The cart changed. Review it and try again.'))
    ++ticket
    reading = false
    publish({ ...view, busy: true })
    try {
      const board = await window.hq.call('carts', { ...change, profile, revision })
      if (active()) publish({ board, busy: false })
      else throw Error(uiText('Reopen the cart to check its status.'))
    } catch (e) {
      if (active()) {
        // A failed acknowledgement may have reached the gateway. Require a
        // new read before enabling edits, even if the window is now hidden.
        publish({ ...view, busy: false, error: errorWords(errorText(e)) })
        void refresh()
      } else void feeds.get(key)?.refresh()
      throw e
    }
  }
  let timer: number | undefined
  let panels = 0
  function sync() {
    window.clearInterval(timer)
    if (!listeners.size || windowHidden()) return
    void refresh()
    timer = window.setInterval(() => {
      if (displayIdle()) window.clearInterval(timer)
      else if (panels || view.board?.carts.length) void refresh()
    }, 20000)
  }
  function subscribe(listener: () => void, panel: boolean) {
    listeners.add(listener)
    if (panel) panels++
    if (listeners.size === 1) {
      window.addEventListener('focus', refresh)
      document.addEventListener(resumedInteraction, sync)
      onVisibilityChange(sync)
      // Multiple product cards mount together, including when a chat is restored.
      queueMicrotask(sync)
    } else if (panel) queueMicrotask(refresh)
    return () => {
      if (panel) panels--
      listeners.delete(listener)
      if (!listeners.size) {
        window.clearInterval(timer)
        window.removeEventListener('focus', refresh)
        document.removeEventListener(resumedInteraction, sync)
        offVisibilityChange(sync)
        feeds.delete(key)
      }
    }
  }
  return { subscribe, snapshot: () => view, refresh, write }
}
const feeds = new Map<string, ReturnType<typeof createFeed>>()

// A checkout can reserve the budget even if the payment handoff fails.
export function refreshCartAfterApproval(thread: ReviewThread) {
  void feeds.get(JSON.stringify([thread.owner, thread.profile]))?.refresh()
}

export function useCartBoard(profile: string, mode: 'panel' | 'card' | 'off' = 'panel') {
  const host = useHQ((s) => s.host)
  const tab = useHQ((s) => s.gatewayTabs?.id)
  const owner = useMemo(() => gatewayScope(host, tab), [host, tab])
  const online = useHQ((s) => mode !== 'off' && available(s, profile))
  const key = online ? JSON.stringify([owner, profile]) : ''
  const subscribe = useCallback(
    (listener: () => void) => {
      if (!key) return () => {}
      if (!feeds.has(key)) feeds.set(key, createFeed(key, owner, profile))
      return feeds.get(key)!.subscribe(listener, mode === 'panel')
    },
    [key, owner, profile, mode],
  )
  const state = useSyncExternalStore(subscribe, () => feeds.get(key)?.snapshot() ?? empty)
  const refresh = useCallback(() => feeds.get(key)?.refresh(), [key])
  async function write(change: Change<Request>, revision = state.board?.revision) {
    const feed = feeds.get(key)
    if (!feed || revision === undefined) throw Error(uiText('Reopen the cart to check its status.'))
    return feed.write(change, revision)
  }
  return { ...state, online, owner, refresh, write }
}

export function lineOptions(line: CartLine) {
  return line.options.map(({ name, value }) => name + ' · ' + value).join(' / ')
}

export function itemCount(lines: CartLine[]) {
  const count = lines.reduce((sum, line) => sum + line.qty, 0)
  return count === 1 ? uiText('1 item') : uiText('%@ items').replace('%@', String(count))
}

export function cartStatus(cart: Cart, active: CartLine[]) {
  if (cart.pending) return uiText('Checkout requested')
  if (active.length) return itemCount(active)
  if (cart.lines.length) return uiText('Saved for later')
  if (!cart.orders.length) return uiText('This cart is empty.')
  return uiText('Approval attempted · Check store')
}

export function CartSummary({ t }: { t: Thread }) {
  const signal = useMemo(
    () =>
      t.rows.findLast(
        (row) =>
          (row.role === 'tool' && (row.name === 'show_products' || row.name === 'order_card')) ||
          row.decision?.kind === 'order' ||
          row.decision?.kind === 'shopping' ||
          (row.role === 'user' && row.text.startsWith('[HQ Cart checkout ')),
      ),
    [t.rows],
  )
  const { board, refresh } = useCartBoard(t.profile, signal ? 'card' : 'off')
  const previous = useRef(signal)
  useEffect(() => {
    const prior = previous.current
    previous.current = signal
    if (!signal || !prior || signal === prior) return
    const timer = window.setTimeout(refresh, 350)
    return () => window.clearTimeout(timer)
  }, [signal, refresh])
  const cart = board?.carts.find((c) => c.sid === t.sid)
  if (!cart) return null
  const active = cart.lines.filter((line) => !line.saved)
  const amount = cartSubtotal(active)
  const status = cartStatus(cart, active)
  const value = active.length && amount !== undefined ? cartMoney(amount, cart.currency) : ''
  return (
    <button
      className="cart-summary"
      aria-label={uiText('View cart')}
      aria-description={[status, value].filter(Boolean).join(' · ')}
      onClick={() => openInspectorTab('cart')}
    >
      <ShoppingCart size={16} aria-hidden />
      <strong>{uiText('Cart')}</strong>
      <span className="ellipsis" aria-live="polite">
        {status}
      </span>
      {!!value && <bdi>{value}</bdi>}
      <ChevronRight size={16} aria-hidden />
    </button>
  )
}

type AddProps = {
  thread: ReviewThread
  source: string
  token: string
  review: () => string
  current: () => boolean
  product: Pick<CartLine, 'url' | 'title' | 'store' | 'options'>
  entry: string
  disabled: boolean
}

export function AddToCart({ thread, source, token, review, current, product, entry, disabled }: AddProps) {
  const { board, owner, online, busy, write, error, refresh } = useCartBoard(thread.profile, 'card')
  const [failure, fail] = useState<{ entry: string; message: string }>()
  const [swap, setSwap] = useState<number>()
  const sid = thread.sid
  if (!online || !sid || owner !== thread.owner) return null
  const cart = board?.carts.find((c) => c.sid === sid)
  const options = cart?.lines.filter((line) => !line.saved && !line.locked) ?? []
  const url = new URL(product.url).href.split('#')[0]
  const inCart = cart?.lines.some(
    (line) =>
      !line.saved &&
      line.store === product.store &&
      line.url === url &&
      line.options.length === product.options.length &&
      product.options.every(({ name, value }) =>
        line.options.some((o) => o.name === name && o.value === value),
      ),
  )
  const blocked = disabled || busy || !!error || !board || !!cart?.pending || !!inCart
  async function add(replaceId?: string) {
    if (!sid || blocked || !current()) return
    try {
      fail(undefined)
      await write(
        {
          action: 'add',
          sid,
          source,
          token,
          review: review(),
          generation: thread.generation,
          entry,
          replaceId,
        },
        swap,
      )
    } catch (e) {
      fail({ entry, message: errorWords(errorText(e)) })
    } finally {
      setSwap(undefined)
    }
  }
  return (
    <>
      <button type="button" className="secondary" disabled={blocked} onClick={() => void add()}>
        <ShoppingCart size={15} aria-hidden /> {inCart ? uiText('Added to cart') : uiText('Add to cart')}
      </button>
      {!inCart && !!options.length && (
        <button
          type="button"
          className="secondary"
          disabled={blocked}
          onClick={() => setSwap(board?.revision)}
        >
          {uiText('Replace item…')}
        </button>
      )}
      {error ? (
        <button type="button" className="secondary" onClick={refresh}>
          {uiText('Retry loading cart')}
        </button>
      ) : cart?.pending ? (
        <small>{uiText('Review the pending checkout before editing this cart.')}</small>
      ) : (
        !inCart && failure?.entry === entry && <small role="alert">{failure.message}</small>
      )}
      {swap !== undefined && (
        <Dialog
          header
          label={uiText('Replace item')}
          className="cart-dialog"
          onClose={() => setSwap(undefined)}
        >
          <div className="dialog-body">
            <p>
              {uiText('Choose an item to replace with %@. The quantity stays the same.').replace('%@', () =>
                [product.title, ...product.options.map((o) => o.name + ' · ' + o.value)].join(' / '),
              )}
            </p>
            {swap !== board?.revision ? (
              <p role="alert">{uiText('The cart changed. Review it and try again.')}</p>
            ) : (
              options.map((line) => (
                <button
                  key={line.id}
                  type="button"
                  className="cart-entry"
                  disabled={blocked}
                  onClick={() => void add(line.id)}
                >
                  <span className="cart-entry-text">
                    <strong>
                      {line.qty} × <bdi>{line.title}</bdi>
                    </strong>
                    <small>{[line.store, lineOptions(line)].filter(Boolean).join(' · ')}</small>
                  </span>
                  <span>{uiText('Replace')}</span>
                </button>
              ))
            )}
          </div>
        </Dialog>
      )}
    </>
  )
}
