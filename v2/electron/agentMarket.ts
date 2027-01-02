import { randomUUID } from 'node:crypto'
import { maskSecrets } from '../src/shared/maskSecrets'
import { handleIssue } from '../src/shared/botHandle'
import { record, string } from '../src/shared/identity'
import { GatewayHttpError, type GatewayHttp } from './gatewayHttp'
import { pictureType, publisherBytes } from './marketplace'
import { pinnedInstructions, readAgentInstructions } from './agentInstructions'
import type { ServiceRpc } from './mcpAccounts'

const path = '/api/profiles/catalog'
const publisher = 'https://nousresearch.github.io/hermes-agent/docs/api'
const slug = (id: unknown): id is string => typeof id === 'string' && /^[a-z0-9_-]{1,64}$/.test(id)
const clean = (value: unknown, limit = 200) =>
  string(value)
    .replace(/[\x00-\x09\x0b-\x1f\x7f\u202a-\u202e\u2066-\u2069]/g, ' ')
    .trim()
    .slice(0, limit)
const rows = (value: unknown) => (Array.isArray(value) ? value.map(record) : [])
const labels = (value: unknown) => (Array.isArray(value) ? value.map((v) => clean(v)).filter(Boolean) : [])

// An MCP command is an executable and an argument vector. Keep every boundary
// visible, even for spaces and newlines. Never offer Add after an incomplete review.
function serverTarget(item: Record<string, unknown>) {
  const { command, args, url } = item
  const safe = (value: unknown): value is string =>
    typeof value === 'string' &&
    !/[\u0000\u202a-\u202e\u2066-\u2069]/.test(value) &&
    maskSecrets(value) === value
  if (url && safe(url) && !command) {
    const address = URL.parse(url)
    if (address && !address.username && !address.password && ['http:', 'https:'].includes(address.protocol))
      return url
  }
  if (command && safe(command) && !url && (args == null || (Array.isArray(args) && args.every(safe))))
    return JSON.stringify([command, ...(args ?? [])])
  return ''
}

function starters(value: unknown) {
  return rows(value)
    .map((item) => ({ label: clean(item.label), prompt: clean(item.prompt, 8000) }))
    .filter((item) => item.label && item.prompt)
}

function requirements(value: unknown, kind: 'Connector' | 'Plugin' | 'MCP server' | 'Key') {
  return rows(value)
    .map((item) => {
      const ref = kind === 'Plugin' && /^[0-9a-f]{40}$/.test(string(item.ref)) ? string(item.ref) : ''
      const invalidRef = kind === 'Plugin' && 'ref' in item && !ref
      // Hermes PluginDecl defaults only an omitted flag, and only after validating the revision.
      let required: boolean | null = item.required == null ? kind === 'Key' : item.required === true
      if (kind === 'Plugin' && typeof item.required !== 'boolean')
        required = 'required' in item || invalidRef ? null : !!ref
      return {
        kind,
        name: clean(item.name || item.slug),
        description: clean(item.description, 4000),
        required,
        ref,
        invalidRef,
        // Reveal the command and key names for review, never header or environment values.
        command: kind === 'MCP server' ? serverTarget(item) : '',
        keys:
          kind === 'MCP server' ? [...Object.keys(record(item.headers)), ...Object.keys(record(item.env))] : [],
      }
    })
    .filter((item) => item.name)
}

export function agentListings(value: unknown) {
  const seen = new Set<string>()
  return rows(value).flatMap((row) => {
    const id = row.name
    const title = clean(row.title)
    if (!slug(id) || !title || seen.has(id)) return []
    seen.add(id)
    const version = clean(row.version, 80)
    const bundled = row.bundled === true
    const sha = /^[a-f0-9]{40}$/.test(string(row.sha)) ? string(row.sha) : ''
    const toolsets = labels(row.toolsets)
    const plugins = requirements(row.plugins, 'Plugin')
    const servers = requirements(row.mcpServers, 'MCP server')
    const complete =
      (row.mcpServers == null ||
        (Array.isArray(row.mcpServers) &&
          servers.length === row.mcpServers.length &&
          servers.every((item) => !!item.command))) &&
      (!('plugins' in row) ||
        (Array.isArray(row.plugins) &&
          plugins.length === row.plugins.length &&
          plugins.every((item) => !item.invalidRef && item.required !== null)))
    return [
      {
        id,
        title,
        bundled,
        pinnedInstructions: complete && !!toolsets.length && pinnedInstructions(id, row),
        version,
        sha,
        toolsets,
        reviewed:
          complete &&
          !!version &&
          version === row.version &&
          !!toolsets.length &&
          (row.sha ? !!sha : bundled),
        artwork: bundled || row.avatarPath === '/docs/api/agent-art/' + id + '.webp',
        tier: row.tier === 'official' ? 'Official' : row.tier === 'verified' ? 'Verified' : 'Community',
        maintainer: clean(row.maintainer),
        category: clean(row.category, 64) || 'general',
        description: clean(row.description, 8000),
        instructions: clean(row.instructions, 40000),
        job: clean(row.job, 8000),
        limits: clean(row.notMyJob, 8000),
        requiresHermes: clean(row.requiresHermes),
        repo: clean(row.repo, 1024),
        tags: labels(row.tags),
        featured: Number.isSafeInteger(row.featured) && Number(row.featured) > 0 ? Number(row.featured) : 0,
        skills: rows(row.playbooks ?? row.skills).map((item) => ({
          title: clean(item.title || item.name),
          description: clean(item.description, 4000),
        })),
        starters: starters(row.starters),
        routines: rows(row.routines).map((item) => ({
          name: clean(item.name),
          description: clean(item.description, 4000),
          schedule: clean(item.schedule),
          deliver: clean(item.deliver),
        })),
        needs: [
          ...requirements(row.connectors, 'Connector'),
          ...plugins,
          ...servers,
          ...requirements(row.envRequires, 'Key'),
        ].sort((a, b) => Number(b.required) - Number(a.required)),
      },
    ]
  })
}

export type MarketAgent = ReturnType<typeof agentListings>[number]
export type AgentCopy = {
  id: string
  name: string
  version: string
  recalled: string
  starters: MarketAgent['starters']
}
type Catalog = { entries: MarketAgent[]; installed: AgentCopy[]; source: 'gateway' | 'older' | 'offline' }
type Choice = { profile: string; id: string }
type AddAgent = Choice & { name: string; version: string; sha: string }
type ReviewInstructions = Choice & { version: string }
type AddWithInstructions = ReviewInstructions & { review: string; name: string }
export type AgentMarketOps = {
  agentMarket: [{ profile: string }, Catalog]
  agentArtwork: [Choice, string]
  marketAgentSetup: [Choice & { name?: string }, { tools: string[]; pending: string[] }]
  addMarketAgent: [AddAgent, { name: string; warnings: boolean }]
  reviewAgentInstructions: [ReviewInstructions, { review: string; soul: string }]
  addWithAgentInstructions: [AddWithInstructions, { name: string; warnings: boolean }]
}

async function catalog(http: GatewayHttp, profile: string): Promise<Catalog> {
  let source: Catalog['source'] = 'offline'
  let installed: AgentCopy[] = []
  try {
    const result = await http({ profile, path, limit: 8 * 1024 * 1024 })
    installed = rows(result.installed).flatMap((row) =>
      slug(row.id) && typeof row.name === 'string' && slug(row.name.toLowerCase()) && row.name.toLowerCase() !== 'default'
        ? [
            {
              id: row.id,
              name: row.name,
              version: clean(row.version),
              recalled: clean(row.recalled, 1000) || (row.recalled ? 'Removed from the catalog' : ''),
              starters: starters(row.starters),
            },
          ]
        : [],
    )
    if (result.error || result.ok === false || result.locked || result.managed || result.read_only || result.readonly)
      throw new GatewayHttpError(0)
    if (Array.isArray(result.entries) && Array.isArray(result.installed))
      return { entries: agentListings(result.entries), installed, source: 'gateway' }
    // Some older gateways report their installed copies but have no directory.
    if (Array.isArray(result.installed) && !('entries' in result)) source = 'older'
  } catch (error) {
    if (error instanceof GatewayHttpError && [404, 405, 501].includes(error.status)) source = 'older'
  }
  // Public discovery works without a gateway. Only its own catalog can authorize a package install.
  try {
    const data = await publisherBytes(publisher + '/agents.json', 8)
    const entries = agentListings(JSON.parse(data.toString('utf8')))
    if (entries.length) return { entries, installed, source }
  } catch {
    /* No provider details or gateway addresses in the error. */
  }
  throw Error('Couldn’t load the agent catalog. Check your connection and try again.')
}

type Owner = (profile: string) => string | undefined
export function agentMarketplace(
  http: GatewayHttp,
  owner: Owner,
  writable: Owner,
  names: () => string[],
  added: (name: string) => void,
  rpc?: ServiceRpc,
) {
  // One instance per gateway. A window can name a reviewed listing, never a URL or a package.
  type Review = { entry: MarketAgent; review: string; soul: string }
  type Selection = { scope: string; catalog?: Catalog; instructions?: Review }
  const loaded = new Map<string, Selection>()
  const pictures = new Map<string, Promise<string>>()
  const creating = new Set<string>()
  const changed = () => Error('The agent or gateway changed. Refresh Agents and review it again.')
  function listing({ profile, id }: Choice) {
    const current = loaded.get(profile)
    if (!current?.catalog || current.scope !== owner(profile)) throw changed()
    const entry = current.catalog.entries.find((item) => item.id === id)
    if (!entry) throw changed()
    return { current, entry, scope: current.scope, catalog: current.catalog }
  }
  function instructionListing(q: ReviewInstructions) {
    const { current, entry, scope, catalog } = listing(q)
    if (
      !rpc ||
      writable(q.profile) !== scope ||
      catalog.source !== 'older' ||
      !entry.pinnedInstructions ||
      q.version !== entry.version ||
      catalog.installed.some((copy) => copy.id === entry.id && copy.recalled)
    )
      throw changed()
    return { current, entry, catalog, rpc }
  }
  function reserve(name: string, catalog: Catalog) {
    const issue = handleIssue(typeof name === 'string' ? name : '', [
      ...names(),
      ...catalog.installed.map((c) => c.name),
    ])
    if (issue) throw Error(issue)
    if (creating.has(name)) throw Error('This Bot is already being added.')
    creating.add(name)
  }
  return {
    async agentMarket({ profile }: { profile: string }) {
      const scope = typeof profile === 'string' && owner(profile)
      if (!scope) throw changed()
      const selection: Selection = { scope }
      loaded.set(profile, selection)
      const data = await catalog(http, profile)
      if (scope !== owner(profile) || loaded.get(profile) !== selection) throw changed()
      selection.catalog = data
      return data
    },
    async agentArtwork(q: Choice) {
      const { entry } = listing(q)
      if (!entry.artwork) return ''
      const existing = pictures.get(entry.id)
      if (existing) return existing
      const image = publisherBytes(publisher + '/agent-art/' + entry.id + '.webp', 3)
        .then((bytes) =>
          pictureType(bytes) === 'webp' ? 'data:image/webp;base64,' + bytes.toString('base64') : '',
        )
        .catch(() => '')
      if (pictures.size >= 40) pictures.delete(pictures.keys().next().value!)
      pictures.set(entry.id, image)
      const src = await image
      if (!src) pictures.delete(entry.id)
      return src
    },
    async marketAgentSetup(q: Choice & { name?: string }) {
      const { catalog, scope } = listing(q)
      const { name, id } = q
      if (
        catalog.source !== 'gateway' ||
        (name !== undefined && !catalog.installed.some((c) => c.id === id && c.name === name && !c.recalled))
      )
        throw changed()
      const profile = name ?? q.profile
      const target = owner(profile)
      const current = () => !!target && target === owner(profile) && scope === owner(q.profile)
      if (!current()) throw changed()
      const result = await http({
        profile,
        path: path + '/setup',
        timeout: 60000,
        query: name ? { id, name } : { id },
        current,
      })
      if (
        !current() ||
        result.id !== id ||
        (result.name ?? undefined) !== name ||
        (name && (!Array.isArray(result.plugins) || !Array.isArray(result.requirements)))
      )
        throw changed()
      const pending = [
        ...rows(result.requirements).filter((item) => item.required && item.status !== 'ready'),
        ...rows(result.plugins).filter((item) => item.required && item.ready !== true),
      ].map((item) => clean(item.title || item.name) || 'Unknown')
      return { tools: labels(result.toolsets), pending }
    },
    async reviewAgentInstructions(q: ReviewInstructions) {
      if (Object.keys(q).some((key) => !['profile', 'id', 'version'].includes(key))) throw changed()
      const { current, entry } = instructionListing(q)
      const review = randomUUID()
      const pending = { entry, review, soul: '' }
      current.instructions = pending
      const soul = await readAgentInstructions(entry.id)
      if (instructionListing(q).current !== current || current.instructions !== pending) throw changed()
      pending.soul = soul
      return { review, soul }
    },
    async addWithAgentInstructions(q: AddWithInstructions) {
      if (Object.keys(q).some((key) => !['profile', 'id', 'version', 'name', 'review'].includes(key)))
        throw changed()
      const { current, entry, catalog, rpc } = instructionListing(q)
      const checked = current.instructions
      if (!checked?.soul || checked.entry !== entry || checked.review !== q.review) throw changed()
      const { name } = q
      reserve(name, catalog)
      // A review admits one attempt, even if the gateway never returns a receipt.
      current.instructions = undefined
      try {
        const result = record(
          await rpc(
            'default',
            'profiles.create',
            {
              name,
              description: entry.description.slice(0, 1000),
              soul: checked.soul,
              no_skills: true,
              no_alias: true,
              mirror_credentials: false,
              share_auth: false,
            },
            300000,
          ),
        )
        if (
          writable(q.profile) !== current.scope ||
          result.ok !== true ||
          result.name !== name ||
          result.soul_written !== true ||
          result.error
        )
          throw changed()
        added(name)
        return { name, warnings: Array.isArray(result.warnings) && result.warnings.length > 0 }
      } catch {
        throw Error('Couldn’t confirm the new Bot. Refresh Agents and check your Bots before trying again.')
      } finally {
        creating.delete(name)
      }
    },
    async addMarketAgent(q: AddAgent) {
      const { profile, id, name } = q
      const { entry, catalog, scope } = listing(q)
      const current = () => writable(profile) === scope
      if (
        !current() ||
        catalog.source !== 'gateway' ||
        !entry.reviewed ||
        q.version !== entry.version ||
        q.sha !== entry.sha ||
        catalog.installed.some((copy) => copy.id === id && copy.recalled)
      )
        throw changed()
      reserve(name, catalog)
      try {
        const result = await http({
          profile,
          path,
          method: 'POST',
          purpose: 'native-profile-create',
          timeout: 300000,
          current,
          body: {
            id,
            name,
            expected_version: entry.version,
            ...(entry.sha && { expected_sha: entry.sha }),
            ...(entry.title.length <= 64 && { display_name: entry.title }),
          },
        })
        if (!current() || result.name !== name || result.ok === false || result.error) throw changed()
        added(name)
        catalog.installed.push({ id, name, version: entry.version, recalled: '', starters: entry.starters })
        return { name, warnings: Array.isArray(result.warnings) && result.warnings.length > 0 }
      } catch (error) {
        if (error instanceof GatewayHttpError && error.status >= 400 && error.status < 500) throw error
        throw Error('Couldn’t confirm the new Bot. Refresh Agents and check your Bots before trying again.')
      } finally {
        creating.delete(name)
      }
    },
  }
}
