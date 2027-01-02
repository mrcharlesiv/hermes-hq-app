import { randomUUID } from 'node:crypto'
import type {
  CanonicalProfilesResult,
  ProfilesConfigureResult,
} from '../vendor/hermes/gateway-contract.generated'
import { decisionState, expiresAt } from '../src/shared/cardActions'
import { cardId, cardsFor, type Card } from '../src/shared/chatCards'
import {
  cartConflict,
  cartDocument,
  cartKey,
  cartPrompt,
  cartReview,
  changeCart,
  productLine,
  readCarts,
  reserveOrder,
  type CartRequest,
} from '../src/shared/carts'
import { noPayments, paymentsAvailable } from '../src/shared/payments'
import { record } from '../src/shared/identity'
import type { CardCapabilities } from './cardCapabilities'
import { cardDecision, currentCard } from './cardAnswers'
import type { Hermes } from './gateway'
import type { Recovery } from './recovery'

const unavailable = 'Reconnect to the original Bot to use this cart.'
const unsupported = 'Update the gateway to sync carts safely.'

export class ShoppingCarts {
  constructor(
    private hermes: Pick<Hermes, 'client' | 'hasChat' | 'open' | 'send'>,
    private scope: (profile: string, write: boolean) => string | undefined,
    private cards: Pick<CardCapabilities, 'verify'>,
    private recovery: Pick<Recovery, 'track' | 'list'>,
    private warn: () => void,
  ) {}

  // Never merge checkout decisions, or retry them on a different connection.
  private async session(profile: string, write: boolean, allowLegacy = false) {
    if (!paymentsAvailable()) throw Error(noPayments)
    if (!profile || typeof profile !== 'string' || profile.startsWith('room:')) throw Error(unavailable)
    const origin = this.scope(profile, write)
    if (!origin) throw Error(unavailable)
    const current = () => {
      if (origin !== this.scope(profile, write)) throw Error(unavailable)
    }
    const client = this.hermes.client('default')
    const { profiles } = await client.request<CanonicalProfilesResult>('profiles.list', {
      include_sessions: false,
    })
    current()
    const matches = profiles.filter((p) => p.name === profile)
    if (matches.length !== 1) throw Error(unavailable)
    const [owner] = matches
    if (record(owner.ui_meta?.['hermes-bots']).hidden === true) throw Error(unavailable)
    const legacy =
      allowLegacy && owner.ui_meta_revisions === undefined && owner.ui_meta?.[cartKey] === undefined
    if (
      (!legacy &&
        (!owner.ui_meta_revisions ||
          typeof owner.ui_meta_revisions !== 'object' ||
          Array.isArray(owner.ui_meta_revisions))) ||
      (owner.ui_meta !== undefined &&
        (!owner.ui_meta || typeof owner.ui_meta !== 'object' || Array.isArray(owner.ui_meta)))
    )
      throw Error(unsupported)
    const board = readCarts(owner.ui_meta?.[cartKey], owner.ui_meta_revisions?.[cartKey] ?? 0)
    const save = async () => {
      current()
      if (!write || legacy) throw Error(unavailable)
      const result = await client.request<ProfilesConfigureResult>('profiles.configure', {
        name: profile,
        ui_meta: { [cartKey]: cartDocument(board, Date.now()) },
        ui_meta_expected_revisions: { [cartKey]: board.revision },
      })
      current()
      if (result.applied?.ui_meta_conflicts?.[cartKey]) throw Error(cartConflict)
      const revision = result.applied?.ui_meta_revisions?.[cartKey]
      if (!result.ok || !result.applied?.ui_meta || revision !== board.revision + 1)
        throw Error('Could not confirm the cart update. Refresh before trying again.')
      board.revision = revision
    }
    return { board, save, current }
  }

  async apply(q: CartRequest) {
    const { profile, action } = q
    const { board, save, current } = await this.session(profile, action !== 'list')
    if (q.action === 'list') return board
    if (q.revision !== board.revision) throw Error(cartConflict)
    const { sid } = q
    let product
    if (q.action === 'add') {
      const reviewed = await currentCard(this.hermes, q)
      await this.cards.verify(profile, 'shopping')
      await cardDecision({ ...q, action: 'buy' }, reviewed)
      product = productLine(reviewed.card, q.entry, randomUUID())
    }
    const cart = changeCart(board, q, Date.now(), product)
    if (q.action !== 'prepare' || !cart) {
      await save()
      return board
    }
    if (!this.hermes.hasChat(profile, sid)) throw Error(unavailable)
    const chat = await this.hermes.open({ profile, sid })
    if (
      chat.sid !== sid ||
      chat.readonly ||
      chat.archived ||
      chat.held ||
      chat.prompts.length ||
      chat.running ||
      chat.queued.length ||
      this.recovery.list().some((r) => r.profile === profile && r.sid === sid)
    )
      throw Error('Finish pending work and check unconfirmed messages in the original chat first.')
    const index = chat.rows.findLastIndex((row) => row.role === 'tool' && row.name === 'order_card')
    const prior = index >= 0 && cardsFor(chat.rows[index])[0]
    if (prior && !prior.readOnly && !decisionState(prior, await cardId(prior), chat.rows.slice(index + 1)))
      throw Error('Review or cancel the previous order in this chat first.')
    await this.cards.verify(profile, 'order')
    const outgoing = { id: 'cart-' + randomUUID(), profile, sid, text: cartPrompt(cart), files: [] }
    // A failed acknowledgement must leave a visible, recoverable pending request.
    await save()
    const result = await this.recovery.track(
      outgoing,
      (assigned) => {
        current()
        if (!this.hermes.hasChat(profile, sid)) throw Error(unavailable)
        return this.hermes.send(outgoing, assigned)
      },
      this.warn,
    )
    current()
    if (result.status === 'unknown' || result.sid !== sid)
      throw Error('Delivery is uncertain. Check the original chat before trying again.')
    return board
  }

  async claim(profile: string, sid: string, marker: number | undefined, card: Card, editing: boolean) {
    // A truncated transcript may omit the checkout request. A pending cart
    // must still prevent this order being approved as an independent purchase.
    const { board, save } = await this.session(profile, true, marker === undefined)
    const cart = board.carts.find((c) => c.sid === sid)
    if (marker === undefined && !cart?.pending) return
    if (editing || !cart || expiresAt(card) <= Date.now()) throw Error(cartReview)
    reserveOrder(cart, marker, card, Date.now())
    await save()
    if (expiresAt(card) <= Date.now()) throw Error(cartReview)
  }

  async cancelled(profile: string, sid: string, marker: number) {
    const { board, save } = await this.session(profile, true)
    const cart = board.carts.find((c) => c.sid === sid)
    if (cart?.pending?.at !== marker) return
    changeCart(board, { action: 'release', profile, sid, revision: board.revision }, Date.now())
    await save()
  }
}
