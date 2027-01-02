import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import test from 'node:test'
import { ShoppingCarts } from '../electron/carts'
import { cardAnswers, cardDecision, reviewedCard } from '../electron/cardAnswers'
import type { Hermes } from '../electron/gateway'
import type { Recovery } from '../electron/recovery'
import {
  cartDocument,
  cartKey,
  cartMarker,
  cartPrompt,
  cartRemaining,
  cartSubtotal,
  changeCart,
  productLine,
  readCarts,
  reserveOrder,
  type CartBoard,
  type CartRequest,
} from '../src/shared/carts'
import { cardsFor, cardId, reviewDetails } from '../src/shared/chatCards'
import type { Chat, Message, Ops, Outgoing } from '../src/shared/types'

const store = 'Paper House'
const profile = 'jade'
const sid = 'notebooks'
const at = 1800000000000
const id = randomUUID()
const item = {
  title: 'Notebook',
  store,
  price: 12.75,
  currency: 'USD',
  stock: 'in',
  url: 'https://stationery.example.test/notebook',
  options: [{ name: 'Paper', value: 'Dot', values: ['Dot', 'Plain'] }],
}
function tool(name: string, args: object, callId: string = name): Message {
  return {
    id: 'row:' + callId,
    role: 'tool',
    callId,
    name,
    args: JSON.stringify(args),
    text: '',
    result: '{"ok":true}',
    time: Date.now(),
  }
}
const product = tool('show_products', { products: [item] })
const productCard = cardsFor(product)[0]
const quote = { store, total: 12.75, currency: 'USD', pay_with: 'Shop Pay', items: [{ ...item, qty: 1 }] }
const order = tool('order_card', quote)
const orderCard = cardsFor(order)[0]
const base = { profile, sid, revision: 0 }
async function review(row: Message) {
  const [card] = cardsFor(row)
  return {
    ...base,
    generation: 1,
    source: 'call:' + row.callId,
    token: await cardId(card),
    entry: '',
    review: reviewDetails(card),
  }
}
async function setup() {
  const add = { ...(await review(product)), action: 'add' as const }
  const board = readCarts(undefined, 0)
  const cart = changeCart(board, add, at, productLine(productCard, '', id))!
  return { add, board, cart }
}

test('the cart accepts only offered variants and never assumes an alternate price', async () => {
  const { board, add, cart } = await setup()
  assert.equal(cartSubtotal(cart.lines), 1275)
  const alternate = productLine(productCard, '["Plain"]', randomUUID())
  assert.equal(alternate.item.price, undefined)
  assert.throws(() => productLine(productCard, '["Other"]', randomUUID()))
  assert.throws(() => changeCart(board, add, at, productLine(productCard, '', randomUUID())), /already/)
  assert.throws(() => changeCart(board, add, at, { ...alternate, currency: 'CAD' }), /currency/)
  changeCart(board, { ...base, action: 'edit', id, qty: 3 }, at)
  changeCart(board, { ...base, action: 'edit', id, locked: true }, at)
  assert.throws(() => changeCart(board, { ...base, action: 'edit', id, qty: 0 }, at), /Unlock/)
  assert.throws(() => changeCart(board, { ...base, action: 'clear' }, at), /Unlock/)
  assert.throws(() => changeCart(board, { ...add, replaceId: id }, at, alternate))
  changeCart(board, { ...base, action: 'edit', id, locked: false }, at)
  changeCart(board, { ...add, replaceId: id }, at, alternate)
  assert.equal(cart.lines[0].qty, 3)
  assert.equal(cartSubtotal(cart.lines), undefined)
  changeCart(board, { ...base, action: 'edit', id: alternate.item.id, saved: true }, at)
  const renamed = { ...alternate, item: { ...alternate.item, title: 'Different notebook' } }
  assert.throws(() => changeCart(board, add, at, renamed), /already/)
  assert.equal(cartSubtotal(cart.lines), 0)
  assert.throws(() => changeCart(board, { ...base, action: 'prepare', store }, at))
})

test('reject invalid links, unreadable snapshots and attempts to overwrite newer data', async () => {
  const { board, cart } = await setup()
  const link = item.url + '?keywords=coffee&design=plum'
  assert.equal(productLine({ ...productCard, link }, '', id).item.url, link)
  for (const link of [
    'http://example.test/',
    'https://127.0.0.1/',
    'https://user:password@example.test/',
    'https://shop.local/',
    'https://shop.ts.net/',
    'https://shop.home.arpa/',
    'https://shop.example.test:9999/',
    'https://shop.example.test/?access_token=value',
    'https://app.link.com/activity/approve/secret',
    'https://www.paypal.com/checkoutnow',
    'https://shop.example.test/?design_signature=secret',
  ]) {
    assert.throws(() => productLine({ ...productCard, link }, '', id))
  }
  for (const qty of [-1, 0.1, 100, NaN, Infinity]) {
    assert.throws(() => changeCart(board, { ...base, action: 'edit', id, qty }, at))
  }
  assert.throws(() => changeCart(board, { ...base, action: 'budget', budget: 1200, revision: 4 }, at))
  const doc = cartDocument(board, at)
  assert.equal(readCarts(JSON.parse(JSON.stringify(doc)), 1).carts[0].lines[0].id, id)
  for (const value of [
    null,
    undefined,
    { ...doc, v: 2 },
    { ...doc, extra: true },
    { ...doc, data: { carts: [cart, cart] } },
    { ...doc, data: { carts: [{ ...cart, orders: [{ store, at, status: 'confirmed', total: 50 }] }] } },
  ]) {
    assert.throws(() => readCarts(value, 1))
  }
  cart.lines = Array.from({ length: 60 }, (_, i) => ({
    ...cart.lines[0],
    id: randomUUID(),
    url: item.url + i + 'x'.repeat(1024),
  }))
  assert.throws(() => cartDocument(board, at), /full/)
})

test('the add-on limit counts active product lines in one store, not quantities or saved items', async () => {
  const { board, cart } = await setup()
  const line = cart.lines[0]
  cart.lines = Array.from({ length: 21 }, (_, i) => ({
    ...line,
    id: randomUUID(),
    url: line.url + i,
    qty: 2,
  }))
  const request = { ...base, action: 'prepare' as const, store }
  assert.throws(() => changeCart(board, request, at), /20 different items/)
  assert.equal(cart.pending, undefined)
  cart.lines[0].saved = true
  cart.lines.push({ ...line, store: 'Another store' })
  changeCart(board, request, at)
  assert.equal(JSON.parse(cartPrompt(cart).split('\n').at(-1)!).items.length, 20)
})

test('approval only reserves reviewed lines at one store, including taxes against the remaining budget', async () => {
  const { board, cart, add } = await setup()
  const other = productLine({ ...productCard, overline: 'Second store', title: 'Pen' }, '', randomUUID())
  changeCart(board, add, at, other)
  changeCart(board, { ...base, action: 'budget', budget: 1200 }, at)
  assert.throws(() => changeCart(board, { ...base, action: 'prepare', store }, at), /budget/)
  changeCart(board, { ...base, action: 'budget', budget: 1800 }, at)
  changeCart(board, { ...base, action: 'prepare', store }, at)
  assert.doesNotMatch(cartPrompt(cart), /Second store|: pay\]/)
  assert.throws(() => changeCart(board, { ...base, action: 'edit', id, qty: 2 }, at))
  assert.throws(() => reserveOrder(cart, at - 1, orderCard, at))
  for (const patch of [
    { store: 'Other' },
    { currency: 'CAD' },
    { estimated: true },
    { total: 19, charges: [{ label: 'Tax', amount: 6.25 }] },
    { items: [] },
    ...[
      { qty: 2 },
      { qty: undefined },
      { backup: 'substitute' },
      { title: 'Pad' },
      { options: [] },
      { url: undefined },
      { url: item.url + '-different' },
    ].map((delta) => ({ items: [{ ...quote.items[0], ...delta }] })),
  ]) {
    assert.throws(() => reserveOrder(cart, at, { ...orderCard, data: { ...orderCard.data, ...patch } }, at))
  }
  assert.equal(cart.orders.length, 0)
  reserveOrder(cart, at, orderCard, at + 1)
  assert.equal(cartRemaining(cart), 525)
  assert.deepEqual(cart.lines, [other.item])
  assert.deepEqual(cart.orders, [{ store, at: at + 1, total: 1275, status: 'submitted' }])
  assert.throws(() => reserveOrder(cart, at, orderCard, at))
  assert.throws(
    () => changeCart(board, { ...base, action: 'prepare', store: other.item.store }, at),
    /budget/,
  )
})

test('a cart request survives a corrected order, but cannot authorize a second purchase', async () => {
  const { board, cart } = await setup()
  changeCart(board, { ...base, action: 'prepare', store }, at)
  const request: Message = { role: 'user', id: 'row:2', text: cartPrompt(cart), time: at }
  const retry = tool('order_card', quote, 'retry')
  const source = 'call:retry'
  assert.equal(cartMarker([request, order, retry], source), at)
  assert.equal(cartMarker([{ ...request, text: '[HQ Cart checkout ]' }, retry], source), 0)
  assert.equal(
    cartMarker(
      [
        request,
        order,
        { ...request, decision: { kind: 'order', choice: 'cancel', id: 'o-12345678' } },
        retry,
      ],
      source,
    ),
    undefined,
  )
  changeCart(board, { ...base, action: 'release' }, at + 1)
  assert.throws(() => reserveOrder(cart, at, orderCard, at + 2))
  assert.equal(cart.lines.length, 1)
})

// Exercise two independent app windows against one gateway revision, including
// the interval between a committed write and a lost transport acknowledgement.
function gateway(board: CartBoard) {
  let revision = 1
  let document = cartDocument(board, at)
  let scope = 'original'
  let loseReply = false
  let loseWrite = false
  const rows: Message[] = [product]
  const sent: Outgoing[] = []
  const client = {
    async request(
      method: string,
      params: {
        name?: string
        ui_meta: Record<string, typeof document>
        ui_meta_expected_revisions: Record<string, number>
      },
    ) {
      if (method === 'profiles.list')
        return {
          profiles: [
            {
              name: profile,
              ui_meta: { [cartKey]: structuredClone(document) },
              ui_meta_revisions: { [cartKey]: revision },
            },
          ],
        }
      assert.equal(method, 'profiles.configure')
      assert.equal(params.name, profile)
      if (params.ui_meta_expected_revisions[cartKey] !== revision)
        return { ok: false, applied: { ui_meta_conflicts: { [cartKey]: true } } }
      document = params.ui_meta[cartKey]
      revision++
      if (loseWrite) throw Error('Write acknowledgement lost')
      return { ok: true, applied: { ui_meta: true, ui_meta_revisions: { [cartKey]: revision } } }
    },
  }
  const hermes = {
    client: () => client,
    hasChat: () => true,
    open: async () => ({ sid, profile, generation: 1, prompts: [], queued: [], running: false, rows }),
    send: async (outgoing: Outgoing) => {
      sent.push(outgoing)
      if (!loseReply) rows.push({ id: 'row:request', role: 'user', text: outgoing.text, time: Date.now() })
      return { sid, status: loseReply ? 'unknown' : 'sent', run: '' }
    },
  } as unknown as Hermes
  const recovery = {
    list: () => [],
    track: (_: Outgoing, deliver: () => Promise<unknown>) => deliver(),
  } as unknown as Recovery
  const carts = new ShoppingCarts(
    hermes,
    () => scope,
    { verify: async () => {} },
    recovery,
    () => {},
  )
  const prepare: CartRequest = { ...base, action: 'prepare', store, revision }
  const pay = () => cardAnswers(hermes, recovery, () => {}, undefined, undefined, undefined, carts)
  return {
    carts,
    sent,
    rows,
    prepare,
    pay,
    snapshot: () => readCarts(document, revision),
    switchBot: () => {
      scope = 'another'
    },
    loseReply: () => {
      loseReply = true
    },
    loseWrite: () => {
      loseWrite = true
    },
  }
}

test('the original generation, product identity and reviewed options are rechecked before writing', async () => {
  const api = gateway({ revision: 0, carts: [] })
  const add = { ...(await review(product)), revision: 1, action: 'add' as const }
  await assert.rejects(api.carts.apply({ ...add, generation: 2 }), /conversation changed/)
  await assert.rejects(api.carts.apply({ ...add, review: 'another product' }), /result changed/)
  await assert.rejects(api.carts.apply({ ...add, entry: '["Off menu"]' }))
  assert.equal(api.snapshot().revision, 1)
  assert.equal((await api.carts.apply(add)).carts[0].lines[0].price, 1275)
  const reading = api.carts.apply({ action: 'list', profile })
  api.switchBot()
  await assert.rejects(reading, /original Bot/)
  assert.equal(api.sent.length, 0)
})

test('concurrent approval attempts reserve once before the first message is sent', async () => {
  const api = gateway((await setup()).board)
  await api.carts.apply(api.prepare)
  const id = await cardId(orderCard)
  api.rows.push({ ...order, result: JSON.stringify({ order: 'waiting', id }) })
  const q: Ops['answerCard'][0] = { ...(await review(order)), action: 'pay' }
  const reviewed = {
    ...(await reviewedCard(api.rows, q)),
    chat: { rows: api.rows, queued: [] } as unknown as Chat,
  }
  await assert.rejects(cardDecision(q, reviewed), /original cart/)
  await assert.rejects(api.pay()({ ...q, action: 'cancel', entry: '{"0":3}' }), /original cart/)
  const results = await Promise.allSettled([api.pay()(q), api.pay()(q)])
  assert.equal(results.filter((r) => r.status === 'fulfilled').length, 1)
  assert.equal(api.snapshot().carts[0].orders.length, 1)
  assert.equal(api.sent.length, 2)
  assert.match(api.sent[0].text, /Do not submit/)
  assert.match(api.sent[1].text, /: pay\]/)
  await assert.rejects(api.pay()(q))
  assert.equal(api.sent.length, 2)
})

test('uncertain quote delivery and lost approval writes never retry automatically', async () => {
  const { board } = await setup()
  const api = gateway(board)
  api.loseReply()
  await assert.rejects(api.carts.apply(api.prepare), /uncertain/)
  const current = api.snapshot()
  assert.equal(current.carts[0].pending?.store, store)
  await assert.rejects(api.carts.apply({ ...api.prepare, revision: current.revision } as CartRequest))
  assert.equal(api.sent.length, 1)
  const other = gateway(board)
  await other.carts.apply(other.prepare)
  other.rows.push(order)
  other.loseWrite()
  const q = { ...(await review(order)), action: 'pay' }
  await assert.rejects(other.pay()(q), /acknowledgement lost/)
  await assert.rejects(other.pay()(q), /original cart/)
  assert.equal(other.sent.length, 1)
  assert.equal(other.snapshot().carts[0].orders[0].status, 'submitted')
})

test('a partial transcript cannot skip the budget check, and cancelling a quote restores the cart', async () => {
  const api = gateway((await setup()).board)
  await api.carts.apply(api.prepare)
  const [request] = api.rows.splice(1, 1)
  api.rows.push(order)
  const q = await review(order)
  await assert.rejects(api.pay()({ ...q, action: 'pay' }), /original cart/)
  assert.equal(api.sent.length, 1)
  api.rows.splice(1, 0, request)
  await api.pay()({ ...q, action: 'cancel' })
  const cart = api.snapshot().carts[0]
  assert.equal(api.sent.length, 2)
  assert.equal(cart.pending, undefined)
  assert.equal(cart.lines.length, 1)
  assert.deepEqual(cart.orders, [])
})
