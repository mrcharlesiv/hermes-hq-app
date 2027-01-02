import { useEffect, useMemo, useRef, useState } from 'react'
import {
  ArrowLeft,
  ArrowUpRight,
  Bookmark,
  ChevronRight,
  Clock,
  Ellipsis,
  Lock,
  LockOpen,
  Minus,
  Plus,
  RefreshCw,
  ShoppingCart as CartIcon,
  Store,
  Trash2,
  Wallet,
} from 'lucide-react'
import {
  chooseInfo,
  current,
  get,
  loadChat,
  navigate,
  openInspectorTab,
  openOutside,
  selectBot,
  toast,
  useHQ,
} from '../store'
import { gatewayScope } from '../sessionReads'
import { threadMeta } from '../threadViews'
import {
  cartMoney,
  cartRemaining,
  cartSubtotal,
  orderLineLimit,
  splitOrder,
  type CartLine,
  type ShoppingCart,
} from '../shared/carts'
import type { Thread } from '../shared/types'
import { errorWords } from '../shared/errorWords'
import { errorText } from '../shared/identity'
import { uiText } from '../shared/localization'
import { cartPhotos } from '../shared/cardPhotos'
import { cardsFor } from '../shared/chatCards'
import { PhotoTile } from './CardPhotos'
import { anchor, Button, Dialog, Feedback, Menu, type Action, type MenuPoint } from './ui'
import { useCartBoard, itemCount, lineOptions, cartStatus } from './CartChat'

type Feed = ReturnType<typeof useCartBoard>
type Change = Parameters<Feed['write']>[0]
type Review = { revision: number } & (
  | { action: 'budget' | 'clear' | 'release' }
  | { action: 'prepare'; store: string }
  | { action: 'remove'; line: CartLine }
)

function when(ms: number) {
  return new Date(ms).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })
}

function amountText(cart: ShoppingCart, lines = cart.lines) {
  const amount = cartSubtotal(lines)
  return (amount === undefined ? '' : cartMoney(amount, cart.currency)) || uiText('Price to check')
}

function CartActions({ label, items }: { label: string; items: Action[] }) {
  const [at, show] = useState<MenuPoint>()
  return (
    <>
      <Button
        plain
        icon={Ellipsis}
        label={label}
        aria-haspopup="menu"
        aria-expanded={!!at}
        onClick={(event) => show(at ? undefined : anchor(event, false, true))}
      />
      {at && (
        <Menu
          at={at}
          items={items}
          close={() => {
            show(undefined)
            at.trigger?.focus({ preventScroll: true })
          }}
        />
      )}
    </>
  )
}

function ChatLink({
  profile,
  sid,
  inspector = false,
}: {
  profile: string
  sid: string
  inspector?: boolean
}) {
  async function open() {
    const owner = gatewayScope(get().host, get().gatewayTabs?.id)
    await selectBot(profile, sid)
    const s = get()
    if (
      inspector &&
      !s.workspace &&
      current()?.profile === profile &&
      current()?.sid === sid &&
      owner === gatewayScope(s.host, s.gatewayTabs?.id)
    )
      openInspectorTab('cart')
  }
  return (
    <button className={inspector ? 'primary' : 'secondary'} onClick={() => void open().catch(toast)}>
      {inspector ? uiText('Review in chat') : uiText('Open chat')} <ArrowUpRight size={15} aria-hidden />
    </button>
  )
}

function Status({ feed }: { feed: Feed }) {
  if (!feed.online) return <p role="status">{uiText('Connect to a writable Hermes Bot to use carts.')}</p>
  return <Feedback loading={!feed.board && !feed.error} error={feed.error} reload={feed.refresh} />
}

function CartEntry({ cart, title, show }: { cart: ShoppingCart; title?: string; show: () => void }) {
  const items = cart.lines.filter((line) => !line.saved)
  const stores = [...new Set((items.length ? items : cart.lines).map((l) => l.store))]
  const latest = cart.orders.at(-1)
  return (
    <button className="cart-entry" onClick={show}>
      <span className="cart-entry-icon">
        <CartIcon size={19} aria-hidden />
      </span>
      <span className="cart-entry-text">
        <strong className="ellipsis">{title || stores.join(' · ') || latest?.store || uiText('Cart')}</strong>
        {!!cart.lines.length && <span className="ellipsis">{cart.lines.map((l) => l.title).join(', ')}</span>}
        <small>
          {cartStatus(cart, items)} · {when(cart.updated)}
        </small>
      </span>
      {!!items.length && <strong>{amountText(cart)}</strong>}
      <ChevronRight size={16} aria-hidden />
    </button>
  )
}

export function Carts({ profile }: { profile: string }) {
  const feed = useCartBoard(profile)
  const chats = useHQ(threadMeta)
  const titles = useMemo(() => {
    const map = new Map<string, string>()
    for (const chat of Object.values(chats)) {
      if (chat.profile === profile && chat.sid && chat.title) map.set(chat.sid, chat.title)
    }
    return map
  }, [chats, profile])
  const [query, search] = useState('')
  const [selection, select] = useState<string>()
  const list = useRef<HTMLDivElement>(null)
  const last = useRef<number>(0)
  const carts = feed.board?.carts ?? []
  const cart = carts.find((c) => c.sid === selection)
  const term = query.trim().toLocaleLowerCase()
  const matches = carts
    .filter(
      (c) =>
        !term ||
        titles.get(c.sid)?.toLocaleLowerCase().includes(term) ||
        c.lines.some((l) =>
          [l.store, l.title, lineOptions(l)].some((s) => s.toLocaleLowerCase().includes(term)),
        ) ||
        c.orders.some((o) => o.store.toLocaleLowerCase().includes(term)),
    )
    .sort((a, b) => b.updated - a.updated)
  useEffect(() => {
    if (selection && feed.board && !cart) select(undefined)
  }, [selection, feed.board, cart])
  const back = () => {
    select(undefined)
    requestAnimationFrame(() => {
      const entries = list.current?.querySelectorAll<HTMLButtonElement>('.cart-entry')
      const target = entries?.[last.current] ?? entries?.[0] ?? list.current
      target?.focus()
    })
  }
  if (!feed.board) return <Status feed={feed} />
  if (cart)
    return (
      <div className="shopping-carts">
        <div className="cart-toolbar">
          <button className="secondary" data-page-back onClick={back} autoFocus>
            <ArrowLeft size={15} aria-hidden /> {uiText('All carts')}
          </button>
          <ChatLink profile={profile} sid={cart.sid} />
        </div>
        <CartDetail
          key={feed.owner + cart.sid}
          feed={feed}
          profile={profile}
          cart={cart}
          photoRows={Object.values(chats).find((t) => t.profile === profile && t.sid === cart.sid)?.rows}
        />
      </div>
    )
  return (
    <div className="shopping-carts" ref={list} tabIndex={-1}>
      <div className="cart-toolbar">
        <input
          type="search"
          className="field"
          value={query}
          onChange={(e) => search(e.target.value)}
          aria-label={uiText('Search carts')}
          placeholder={uiText('Search items, stores or orders')}
        />
        <Button
          plain
          icon={RefreshCw}
          label={uiText('Refresh carts')}
          disabled={feed.busy}
          onClick={feed.refresh}
        />
      </div>
      <Status feed={feed} />
      {!carts.length ? (
        <div className="cart-empty">
          <CartIcon size={28} aria-hidden />
          <h2>{uiText('No carts yet')}</h2>
          <p>
            {uiText('Ask this Bot to find products, then choose Add to cart. Each chat has its own cart.')}
          </p>
          <button className="primary" onClick={() => void selectBot(profile).catch(toast)}>
            {uiText('Open chat')}
          </button>
        </div>
      ) : !matches.length ? (
        <p>{uiText('No matching carts.')}</p>
      ) : (
        <div className="cart-list">
          {matches.map((c, i) => (
            <CartEntry
              key={c.sid}
              cart={c}
              title={titles.get(c.sid)}
              show={() => {
                last.current = i
                select(c.sid)
              }}
            />
          ))}
        </div>
      )}
    </div>
  )
}

export function CartInspector({ t, sid, close }: { t: Thread; sid: string; close: () => void }) {
  const feed = useCartBoard(t.profile)
  const cart = feed.board?.carts.find((c) => c.sid === sid)
  return (
    <>
      <div className="cart-toolbar">
        <button className="secondary" onClick={() => chooseInfo('activity')}>
          <ArrowLeft size={15} aria-hidden /> {uiText('Activity')}
        </button>
        <button className="secondary" onClick={() => navigate('carts', t.profile)}>
          {uiText('All carts')} <ArrowUpRight size={15} aria-hidden />
        </button>
      </div>
      {cart ? (
        <CartDetail
          key={feed.owner + sid}
          feed={feed}
          profile={t.profile}
          cart={cart}
          thread={t}
          close={close}
        />
      ) : feed.board && !feed.error ? (
        <p role="status">{uiText('This cart is empty.')}</p>
      ) : (
        <Status feed={feed} />
      )}
    </>
  )
}

function CartDetail({
  feed,
  profile,
  cart,
  thread,
  photoRows = thread?.rows,
  close,
}: {
  feed: Feed
  profile: string
  cart: ShoppingCart
  thread?: Thread
  photoRows?: Thread['rows']
  close?: () => void
}) {
  const { sid, lines, orders, budget, currency, pending } = cart
  const [review, show] = useState<Review>()
  const [message, fail] = useState('')
  const [input, type] = useState('')
  const active = lines.filter((l) => !l.saved)
  const saved = lines.filter((l) => l.saved)
  const stores = [...new Set(active.map((line) => line.store))]
  const revision = feed.board!.revision
  const remaining = cartRemaining(cart)
  const locked = lines.some((l) => l.locked)
  const unavailable =
    !!thread && !!(thread.readonly || thread.archived || thread.cachedAt || thread.error || thread.loading)
  const disabled = feed.busy || !!feed.error || unavailable
  const editing = !disabled && !pending
  const waiting =
    !!thread &&
    !!(thread.running || thread.submitting || thread.held || thread.prompts.length || thread.queued.length)
  const stale = review && review.revision !== revision
  const reviewLines = review?.action === 'prepare' ? active.filter((l) => l.store === review.store) : []
  const budgetText = input.trim().replace(',', '.')
  const valid = /^\d{1,12}(?:\.\d{1,2})?$/.test(budgetText) && Number(budgetText) > 0
  const alert = useRef<HTMLParagraphElement>(null)
  const products = useMemo(
    () =>
      photoRows?.filter((row) => row.name === 'show_products' && row.role === 'tool').flatMap(cardsFor) ?? [],
    [photoRows],
  )

  function product(line: CartLine, review = false) {
    const photos = cartPhotos(line, currency, products)
    return (
      <div className="cart-product">
        <PhotoTile {...photos} />
        <div>
          <strong>
            {review && line.qty + ' × '}
            <bdi>{line.title}</bdi>
          </strong>
          {line.saved && (
            <small>
              <bdi>{line.store}</bdi>
            </small>
          )}
          {!!line.options.length && <small>{lineOptions(line)}</small>}
          {!review && line.price !== undefined && line.qty > 1 && (
            <small>
              {line.qty} × {cartMoney(line.price, currency)}
            </small>
          )}
          <bdi>{amountText(cart, [{ ...line, saved: false }])}</bdi>
        </div>
      </div>
    )
  }

  function ask(next: Review) {
    fail('')
    show(next)
  }
  function dismiss() {
    if (feed.busy) return
    fail('')
    show(undefined)
  }
  async function change(next: Change) {
    if (disabled || stale) return
    const key = get().key
    if (
      next.action === 'prepare' &&
      (!thread || waiting || current()?.profile !== profile || current()?.sid !== sid || get().workspace)
    )
      return
    fail('')
    try {
      await feed.write(next, review?.revision ?? revision)
      show(undefined)
      if (
        next.action === 'prepare' &&
        key === get().key &&
        current()?.profile === profile &&
        current()?.sid === sid &&
        !get().workspace
      ) {
        if (get().floatInfo) close?.()
        void loadChat(key, true)
        toast(uiText('Checkout requested. Review the new total in chat.'))
      }
    } catch (e) {
      fail(errorWords(errorText(e)))
      requestAnimationFrame(() => alert.current?.scrollIntoView({ block: 'nearest' }))
    }
  }
  function item(line: CartLine) {
    const { id, qty, title, locked } = line
    const canEdit = editing && !locked
    const edit = (patch: { qty?: number; locked?: boolean; saved?: boolean }) =>
      void change({ action: 'edit', sid, id, ...patch })
    return (
      <div className="cart-line" key={id}>
        {product(line)}
        <div className="cart-actions">
          <div className="cart-stepper">
            <Button
              plain
              size={15}
              icon={Minus}
              label={uiText('Decrease quantity of %@').replace('%@', () => title)}
              disabled={!canEdit || qty <= 1}
              onClick={() => edit({ qty: qty - 1 })}
            />
            <output>{qty}</output>
            <Button
              plain
              size={15}
              icon={Plus}
              label={uiText('Increase quantity of %@').replace('%@', () => title)}
              disabled={!canEdit || qty >= 99}
              onClick={() => edit({ qty: qty + 1 })}
            />
          </div>
          {line.saved ? (
            <button className="cart-link" disabled={!canEdit} onClick={() => edit({ saved: false })}>
              {uiText('Move to cart')}
            </button>
          ) : (
            <Button
              plain
              size={17}
              icon={locked ? Lock : Bookmark}
              disabled={!canEdit}
              label={locked ? uiText('Locked') : uiText('Save for later')}
              onClick={() => edit({ saved: true })}
            />
          )}
          <CartActions
            label={uiText('Actions for %@').replace('%@', () => title)}
            items={[
              {
                icon: ArrowUpRight,
                label: uiText('Open') + ' ' + new URL(line.url).hostname,
                action: () => openOutside(line.url),
              },
              {
                icon: locked ? LockOpen : Lock,
                label: (locked ? uiText('Unlock %@') : uiText('Lock %@')).replace('%@', () => title),
                disabled: !editing,
                action: () => edit({ locked: !locked }),
              },
              {
                icon: Trash2,
                label: uiText('Remove %@').replace('%@', () => title),
                disabled: !canEdit,
                danger: true,
                divider: true,
                action: () => ask({ action: 'remove', line, revision }),
              },
            ]}
          />
        </div>
      </div>
    )
  }
  return (
    <section className="shopping-cart" aria-label={uiText('Cart')}>
      <div className="cart-pair">
        <h2>{uiText('Cart')}</h2>
        <div className="cart-actions">
          <button
            className="cart-link cart-budget"
            disabled={!editing}
            onClick={() => {
              type(budget === undefined ? '' : (budget / 100).toFixed(2))
              ask({ action: 'budget', revision })
            }}
          >
            <Wallet size={15} aria-hidden />
            {budget === undefined ? uiText('Set budget') : uiText('Edit budget')}
          </button>
          <CartActions
            label={uiText('Cart actions')}
            items={[
              { label: uiText('Refresh cart'), icon: RefreshCw, disabled: feed.busy, action: feed.refresh },
              {
                label: uiText('Clear cart…'),
                icon: Trash2,
                disabled: !editing || locked,
                danger: true,
                action: () => ask({ action: 'clear', revision }),
              },
            ]}
          />
        </div>
      </div>
      <Status feed={feed} />
      {unavailable && <p role="status">{uiText('This conversation is read-only.')}</p>}
      {message && !review && (
        <p ref={alert} role="alert">
          {message}
        </p>
      )}
      {stores.length > 1 && (
        <div className="cart-totals">
          <div className="cart-pair">
            <strong>{itemCount(active)}</strong>
            <strong>{amountText(cart)}</strong>
          </div>
          <small>{uiText('Request a separate total for each store.')}</small>
        </div>
      )}
      {pending && (
        <div className="cart-notice">
          <strong>{uiText('Checkout requested')}</strong>
          <span>
            <bdi>{pending.store}</bdi> · {when(pending.at)}
          </span>
          <p>
            {uiText(
              'Review the final items and total in the original chat. Editing is paused during checkout.',
            )}
          </p>
          <div className="cart-actions">
            {thread && (
              <button className="primary" onClick={close}>
                {uiText('Open chat')}
              </button>
            )}
            <button
              className="secondary"
              disabled={disabled || waiting}
              onClick={() => ask({ action: 'release', revision })}
            >
              {uiText('Clear request…')}
            </button>
          </div>
        </div>
      )}
      {!pending && waiting && (
        <small>{uiText('Wait for the current reply and queued messages before confirming.')}</small>
      )}
      {stores.map((store) => {
        const group = active.filter((l) => l.store === store)
        const tooMany = group.length > orderLineLimit
        const total = cartSubtotal(group)
        const exceeds =
          remaining !== undefined && (remaining <= 0 || (total !== undefined && total > remaining))
        return (
          <section className="cart-group" key={store}>
            <h3>
              <Store size={16} aria-hidden /> <bdi>{store}</bdi>
              <small>{itemCount(group)}</small>
            </h3>
            {group.map(item)}
            <div className="cart-pair cart-store-total">
              <div className="cart-pair">
                <small>
                  {uiText('Item subtotal')} · {currency}
                </small>
                <strong>{amountText(cart, group)}</strong>
              </div>
              {thread && !pending && (
                <button
                  className="primary"
                  disabled={!editing || waiting || exceeds || tooMany}
                  onClick={() => ask({ action: 'prepare', store, revision })}
                >
                  {uiText('Prepare checkout')}
                </button>
              )}
            </div>
            {thread && !pending && !tooMany && !exceeds && (
              <small className="cart-quote-note">
                {uiText('Your Bot checks stock and the final total. You approve payment in chat.')}
              </small>
            )}
            {tooMany && <small className="cart-warning">{uiText(splitOrder)}</small>}
            {exceeds && (
              <small className="cart-warning">{uiText('Over budget. Adjust items or edit the budget.')}</small>
            )}
          </section>
        )
      })}
      {!thread && !!stores.length && !pending && <ChatLink profile={profile} sid={sid} inspector />}
      {!!saved.length && (
        <section className="cart-group">
          <h3>
            <Bookmark size={16} aria-hidden />
            {uiText('Saved for later')}
            <small>{itemCount(saved)}</small>
          </h3>
          {saved.map(item)}
        </section>
      )}
      {!!orders.length && (
        <section className="cart-group">
          <h3>{uiText('Orders')}</h3>
          <p>{uiText('HQ cannot verify a charge. Check the store before trying again.')}</p>
          {orders
            .slice()
            .reverse()
            .map((order, i) => (
              <div key={i} className="cart-line">
                <div className="cart-pair">
                  <strong>
                    <bdi>{order.store}</bdi>
                  </strong>
                  <bdi>{cartMoney(order.total, currency)}</bdi>
                </div>
                <span className="cart-state">
                  <Clock size={15} aria-hidden />
                  {uiText('Approval attempted · Check store')}
                </span>
                <small>{when(order.at)}</small>
              </div>
            ))}
        </section>
      )}
      {!pending && !!active.length && (
        <small>
          {uiText('To swap an unlocked item, choose Replace item on a new product in this chat.')}
        </small>
      )}
      {locked && <small>{uiText('Unlock items to edit, remove or replace them.')}</small>}
      <small>{uiText('Updated %@').replace('%@', when(cart.updated))}</small>
      {review && (
        <Dialog
          header
          className="cart-dialog"
          label={
            review.action === 'prepare'
              ? uiText('Prepare checkout')
              : review.action === 'budget'
                ? uiText('Cart budget')
                : review.action === 'release'
                  ? uiText('Clear checkout request?')
                  : review.action === 'remove'
                    ? uiText('Remove item?')
                    : uiText('Clear cart?')
          }
          onClose={dismiss}
          footer={
            <>
              <button
                type="button"
                className="secondary"
                data-focus={review.action !== 'budget' || undefined}
                disabled={feed.busy}
                onClick={dismiss}
              >
                {uiText('Cancel')}
              </button>
              {review.action === 'budget' && budget !== undefined && (
                <button
                  type="button"
                  className="secondary danger"
                  disabled={disabled || stale}
                  onClick={() => void change({ action: 'budget', sid, budget: null })}
                >
                  {uiText('Remove budget')}
                </button>
              )}
              <button
                type="button"
                className={
                  review.action === 'budget' || review.action === 'prepare' ? 'primary' : 'secondary danger'
                }
                disabled={
                  disabled ||
                  stale ||
                  (review.action === 'budget' && !valid) ||
                  ((review.action === 'prepare' || review.action === 'release') && waiting)
                }
                onClick={() => {
                  if (review.action === 'budget') {
                    void change({ action: 'budget', sid, budget: Math.round(Number(budgetText) * 100) })
                  } else if (review.action === 'prepare') {
                    void change({ action: 'prepare', sid, store: review.store })
                  } else if (review.action === 'remove') {
                    void change({ action: 'edit', sid, id: review.line.id, qty: 0 })
                  } else void change({ action: review.action, sid })
                }}
              >
                {review.action === 'prepare'
                  ? uiText('Send request')
                  : review.action === 'budget'
                    ? uiText('Save budget')
                    : review.action === 'release'
                      ? uiText('Clear request')
                      : review.action === 'remove'
                        ? uiText('Remove')
                        : uiText('Clear cart')}
              </button>
            </>
          }
        >
          <div className="dialog-body">
            {stale ? (
              <p role="alert">{uiText('The cart changed. Review it and try again.')}</p>
            ) : review.action === 'budget' ? (
              <>
                <label>
                  {uiText('Budget in %@').replace('%@', currency)}
                  <input
                    className="field"
                    data-focus
                    value={input}
                    inputMode="decimal"
                    maxLength={15}
                    onChange={(e) => type(e.target.value)}
                  />
                </label>
                <small>{uiText('The budget includes all stores, prior approvals, shipping and tax.')}</small>
                {!!input && !valid && (
                  <p role="alert">{uiText('Use a positive amount with up to two decimal places.')}</p>
                )}
              </>
            ) : review.action === 'prepare' ? (
              <>
                <h3>
                  <bdi>{review.store}</bdi>
                </h3>
                {orders.some((o) => o.store === review.store) && (
                  <p role="alert">
                    {uiText('HQ cannot verify a charge. Check the store before trying again.')}
                  </p>
                )}
                {reviewLines.map((line) => (
                  <div key={line.id}>{product(line, true)}</div>
                ))}
                <div className="cart-pair">
                  <span>{uiText('Item subtotal')}</span>
                  <strong>{amountText(cart, reviewLines)}</strong>
                </div>
                <p>
                  {uiText(
                    'Ask the Bot to check this store and return a fresh total in this chat. Sending this request does not authorize payment.',
                  )}
                </p>
                {waiting && (
                  <p>{uiText('Wait for the current reply and queued messages before confirming.')}</p>
                )}
              </>
            ) : review.action === 'release' ? (
              <p>
                {uiText(
                  'Only clear this request after you have checked that checkout stopped. This will unlock the cart. It will not cancel an order or reverse a payment.',
                )}
              </p>
            ) : review.action === 'remove' ? (
              <>
                <strong>
                  {review.line.qty} × <bdi>{review.line.title}</bdi>
                </strong>
                <small>{lineOptions(review.line)}</small>
              </>
            ) : (
              <p>
                {uiText(
                  'Remove all items, saved items, the budget and order history from this cart? This cannot be undone and does not cancel orders.',
                )}
              </p>
            )}
            {(message || feed.error) && (
              <p ref={alert} role="alert">
                {message || feed.error}
              </p>
            )}
          </div>
        </Dialog>
      )}
    </section>
  )
}
