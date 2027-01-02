import { createHash, randomUUID } from 'node:crypto'
import {
  fallbackChanged, maxFallbacks, type FallbackChoice, type FallbackModel, type FallbackSettings,
} from '../../src/shared/hqFallbacks'
import { record } from '../../src/shared/identity'
import { say } from '../dialogText'
import { confirmRequired, type PhoneCaller } from './phoneBots'
import { visible } from './policy'
import { rateLimited } from './quota'
import type { HostProviders } from './providers'
import type { HostStore, StoredBot, StoredChat } from './store'
import { HostError, type DriverEnd, type Fields, type HQModelChoice, type HQProviderID, type RunInput } from './types'

type Plan = { version: string; primary: string; localOnly: boolean; proactive?: boolean; choices: FallbackChoice[] }
export type ConfirmFallbacks = (bot: string, models: FallbackModel[], proactive: boolean) => Promise<boolean>
export type RequestPolicy = Pick<RunInput, 'hasFallback' | 'allowRequest' | 'quota'>
type Attempt = (choice: HQModelChoice, policy: RequestPolicy) => Promise<DriverEnd>
const changed = () => new HostError('CONFLICT', fallbackChanged)
const invalid = () => new HostError('INVALID_REQUEST', 'Choose up to three different, available fallback models.')
const key = (bot: StoredBot) => 'fallbacks.' + bot.order
const valid = (id: unknown): id is string => typeof id === 'string' && id.length <= 400 && id === id.trim() &&
  /^(?:anthropic|openai|openrouter|ollama|lmstudio|custom-[0-9a-f]{8})\/\S/.test(id) && !/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(id)
function split(id: string): HQModelChoice {
  const slash = id.indexOf('/')
  return { provider: id.slice(0, slash) as HQProviderID, model: id.slice(slash + 1) }
}

/** A local setting, excluded from Bot copies and backup. The order and account grants are one atomic write. */
export class HostFallbacks {
  // In memory only. Even saving the same list again creates a new grant.
  private readonly resets = new Map<string, number>()

  constructor(private store: HostStore, private providers: HostProviders, private writable: () => void,
    private tell: (payload: Fields) => void, private now: () => number = Date.now) {}

  private saved(bot: StoredBot): Plan | undefined {
    const row = this.store.db.prepare('SELECT value FROM settings WHERE name=?').get(key(bot))
    if (row) return JSON.parse(String(row.value)) as Plan
  }

  private state(id: unknown) {
    const bot = typeof id === 'string' && this.store.getBot(id)
    if (!bot) throw changed()
    const plan = this.saved(bot)
    const primary = bot.model && this.providers.fallbackTarget(bot.model.provider, bot.model.model, false)
    const revision = createHash('sha256').update(JSON.stringify([bot.order, bot.revision, plan?.version, primary?.stamp])).digest('hex')
    return { bot, plan, primary, revision }
  }

  async get(id: unknown): Promise<FallbackSettings> {
    const before = this.state(id)
    const groups = before.primary ? await this.providers.models(false, driver =>
      !!driver.metersRequests && (!before.primary?.local || !!this.providers.fallbackTarget(driver.id, '', false)?.local)) : []
    const { bot, plan, primary, revision } = this.state(id)
    if (before.bot.order !== bot.order || before.bot.revision !== bot.revision) throw changed()
    const models = new Map<string, FallbackModel>()
    for (const group of groups) for (const model of group.models) {
      const row = this.providers.fallbackTarget(group.provider.id, model.id)
      if (row && valid(row.id) && row.id !== primary?.id && (!primary?.local || row.local)) models.set(row.id, row)
    }
    const order = plan?.choices.map(one => one.id) ?? []
    return {
      botName: visible(bot.name), revision, primary: primary?.id ?? '', supported: !!primary, requireLocal: !!primary?.local,
      proactive: plan?.proactive === true, localOnly: !!primary?.local || !!plan?.localOnly, models: [...models.values()], order,
      stale: !!plan?.choices.length && (plan.primary !== primary?.stamp || plan.choices.some(one => models.get(one.id)?.stamp !== one.stamp)),
    }
  }

  async save(id: unknown, input: unknown, confirm: ConfirmFallbacks, check: () => void) {
    const { revision, localOnly, proactive = false, choices } = record(input)
    if (typeof localOnly !== 'boolean' || !Array.isArray(choices) || choices.length > maxFallbacks) throw invalid()
    if (typeof proactive !== 'boolean' || (proactive && !choices.length)) throw invalid()
    // Copy only the reviewed identifiers. A client cannot supply a URL, account, price or display name.
    const requested = choices.map(item => {
      const { id, stamp } = record(item)
      if (!valid(id) || typeof stamp !== 'string' || !/^[a-f0-9]{64}$/.test(stamp)) throw invalid()
      return { id, stamp }
    })
    if (new Set(requested.map(one => one.id)).size !== requested.length) throw invalid()
    const review = () => {
      check()
      this.writable()
      const { bot, primary, revision: current } = this.state(id)
      if (revision !== current) throw changed()
      const models = requested.map(one => {
        if (!primary || primary.id === one.id || (primary.local && !localOnly)) throw invalid()
        const { provider, model } = split(one.id)
        const row = this.providers.fallbackTarget(provider, model)
        if (!row || row.stamp !== one.stamp) throw changed()
        if (localOnly && !row.local) throw invalid()
        return row
      })
      return { bot, primary, models }
    }
    const before = review()
    if (requested.length && !(await confirm(visible(before.bot.name), before.models, proactive)))
      throw new HostError('CANCELLED', 'Fallback models stayed the same.')
    const { bot, primary } = review()
    const plan: Plan = { version: randomUUID(), primary: primary?.stamp ?? '', localOnly, proactive, choices: requested }
    this.store.db.prepare('INSERT OR REPLACE INTO settings(name,value) VALUES(?,?)').run(key(bot), JSON.stringify(plan))
    return bot
  }

  readonly methods = {
    'hq.fallbacks.get': { scope: 'read' as const, run: async (p: Fields, by?: PhoneCaller) => {
      const result = await this.get(p.agentId)
      by!.here()
      return result
    } },
    'hq.fallbacks.save': { scope: 'admin' as const, run: async (p: Fields, by?: PhoneCaller) => {
      if (p.confirm !== true) throw confirmRequired()
      const bot = await this.save(p.agentId, p, async () => true, () => {
        by!.here()
        by!.check(String(p.agentId))
      })
      const { id, name } = by!.phone
      this.tell({ kind: 'fallbacks', phone: { id, name }, agentId: bot.id, name: bot.name })
      return { saved: true }
    } },
  }

  /** One host run. Never enqueue, resubmit a chat, change a default, or inherit a model's effort. */
  async run(bot: StoredBot, chat: StoredChat, choice: HQModelChoice, signal: AbortSignal,
    safe: () => boolean, attempt: Attempt, notice: (text: string, completed: boolean) => void): Promise<DriverEnd> {
    const plan = this.saved(bot)
    if (!plan?.choices.length) return attempt(choice, {})
    const current = () => {
      const now = this.store.getChat(chat.sid)
      return !signal.aborted && now?.sessionId === chat.sessionId && !now.model &&
        this.store.getBot(bot.id)?.revision === bot.revision && this.saved(bot)?.version === plan.version &&
        this.providers.fallbackTarget(choice.provider, choice.model, false)?.stamp === plan.primary
    }
    const quotaFor = (stamp: string, valid: () => boolean): RunInput['quota'] => {
      if (plan.proactive !== true || !valid()) return
      const key = plan.version + '/' + stamp
      return {
        blocked: () => (this.resets.get(key) ?? 0) > this.now() && valid(),
        observe: until => {
          const now = this.now()
          if (until <= now || !valid()) return
          for (const [id, reset] of this.resets) if (reset <= now) this.resets.delete(id)
          this.resets.set(key, Math.max(until, this.resets.get(key) ?? 0))
        },
      }
    }
    const primary = quotaFor(plan.primary, current)
    const skip = primary?.blocked() && safe()
    let end = skip ? rateLimited(true, true) : await attempt(choice, { hasFallback: true, quota: primary })
    for (const [index, one] of plan.choices.entries()) {
      if (end.reason !== 'failed' || !end.error.clean || !end.error.fallback || !safe() || !current()) break
      const next = split(one.id)
      const target = (listed: boolean) => this.providers.fallbackTarget(next.provider, next.model, listed)
      if (target(false)?.stamp !== one.stamp) continue
      const quota = quotaFor(one.stamp, () => current() && target(false)?.stamp === one.stamp)
      if (quota?.blocked()) continue
      // Reload the chosen catalog on a cold start, and check again for local models moved to a cloud service.
      if (!(await this.providers.availableForFallback(next.provider, next.model, signal))) continue
      const allowed = () => {
        try { this.writable() } catch { return false }
        const model = target(true)
        return current() && model?.stamp === one.stamp && (!plan.localOnly || model.local)
      }
      if (!safe() || !allowed() || quota?.blocked()) continue
      end = await attempt(next, { hasFallback: index + 1 < plan.choices.length, allowRequest: allowed, quota })
      notice(say(skip ? 'Default rate limited · Fallback model · %@' : 'Fallback model · %@', one.id), end.reason === 'done')
    }
    return end
  }
}
