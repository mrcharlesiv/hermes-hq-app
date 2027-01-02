import { createHash, timingSafeEqual } from 'node:crypto'
import { createServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http'
import { record } from '../../src/shared/identity'
import type { SecureCipher } from '../privateRecord'
import { authenticGitHub, isGitHubVerifier } from './workflowGitHub'
import { HostError } from './types'

const digest = (secret: string) => createHash('sha256').update(secret).digest()

/** The shared secret only ever travels inward. Store its verifier outside workflow and run JSON. */
export function webhookVerifier(secret: unknown) {
  if (typeof secret !== 'string' || !/^[A-Za-z0-9_.~-]{32,128}$/.test(secret))
    throw new HostError('INVALID_REQUEST', 'Use a random webhook token of 32 to 128 letters and digits.')
  return digest(secret).toString('hex')
}

/** No public listener, URL credentials, redirects, browser requests or arbitrary callback destinations. */
export class WorkflowWebhook {
  private server?: Server
  constructor(
    private readonly endpoint: (id: string) => { verifier: string; revision: number } | undefined,
    private readonly accept: (id: string, eventId: unknown, text: unknown) => void,
    private readonly port = 18937,
    private readonly github?: {
      cipher?: SecureCipher
      accept(id: string, event: string, delivery: string, digest: string, data: unknown): void
    },
  ) {}

  get listening() { return !!this.server?.listening }
  url(id: string) {
    const address = this.server?.address()
    return 'http://127.0.0.1:' + (address && typeof address !== 'string' ? address.port : this.port) + '/workflows/' + id
  }

  set(on: boolean) {
    if (!on) {
      this.server?.close()
      this.server?.closeAllConnections()
      this.server = undefined
    } else if (!this.server) {
      const server = createServer({ maxHeaderSize: 4096, requestTimeout: 10_000, headersTimeout: 5000 }, (req, res) => {
        res.setHeader('Connection', 'close')
        void this.post(req, res).catch(() => res.writeHead(400).end())
      })
      this.server = server
      server.maxConnections = 12
      server.setTimeout(10_000)
      server.on('error', () => { if (this.server === server) this.set(false) })
      server.listen(this.port, '127.0.0.1').unref()
    }
  }

  private async post(req: IncomingMessage, res: ServerResponse) {
    const id = /^\/workflows\/([a-f0-9-]{36})$/.exec(req.url ?? '')?.[1]
    const token = /^Bearer ([A-Za-z0-9_.~-]{32,128})$/.exec(req.headers.authorization ?? '')?.[1]
    const target = id && this.endpoint(id)
    if (!id || !target || !target.verifier || req.headers.origin !== undefined || req.method !== 'POST')
      return res.writeHead(401).end()
    const signed = isGitHubVerifier(target.verifier)
    const signature = req.headers['x-hub-signature-256']
    const event = req.headers['x-github-event']
    const delivery = req.headers['x-github-delivery']
    if (signed) {
      if (!this.github || req.headers.authorization !== undefined || typeof signature !== 'string' ||
          typeof event !== 'string' || typeof delivery !== 'string' ||
          !/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(delivery)) return res.writeHead(401).end()
    } else if (!token || !timingSafeEqual(Buffer.from(target.verifier, 'hex'), digest(token))) return res.writeHead(401).end()
    if (req.headers['content-type']?.split(';')[0].trim() !== 'application/json') return res.writeHead(415).end()
    const chunks: Buffer[] = []
    let size = 0
    for await (const chunk of req) {
      size += chunk.length
      if (size > 64 * 1024) return res.writeHead(413).end()
      chunks.push(chunk)
    }
    const body = Buffer.concat(chunks)
    // A pause, edit, token rotation or disconnect while reading the body wins.
    const current = this.endpoint(id)
    if (target.verifier !== current?.verifier || target.revision !== current.revision) return res.writeHead(401).end()
    try {
      if (signed && !authenticGitHub(this.github?.cipher, id, target.verifier, body, String(signature)))
        return res.writeHead(401).end()
      const data = record(JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(body)))
      if (signed) {
        this.github!.accept(id, String(event), String(delivery).toLowerCase(), createHash('sha256').update(body).digest('hex'), data)
      } else this.accept(id, data.eventId, data.text)
      res.writeHead(202).end()
    } catch (error) {
      res.writeHead(error instanceof SyntaxError || error instanceof TypeError ||
        (error instanceof HostError && error.code === 'INVALID_REQUEST') ? 400 : 503).end()
    }
  }
}
