import { createHmac, timingSafeEqual } from 'node:crypto'
import type { WorkflowRepository } from '../../src/shared/hqWorkflows'
import { record } from '../../src/shared/identity'
import type { SecureCipher } from '../privateRecord'
import { HostError } from './types'

const prefix = 'github:'
const invalid = () => new HostError('INVALID_REQUEST', 'Check the GitHub repository, numeric ID and event.')
const unavailable = () => new HostError('UNAVAILABLE', 'Unlock secure storage on this computer and try again.')

export function checkedRepository(raw: unknown): WorkflowRepository {
  const { name, id, event } = record(raw)
  if (typeof name !== 'string' || !/^[a-zA-Z0-9][a-zA-Z0-9-]{0,38}\/[a-zA-Z0-9_.-]{1,100}$/.test(name) ||
      typeof id !== 'string' || !/^[1-9]\d{0,15}$/.test(id) || !Number.isSafeInteger(Number(id)) ||
      (event !== 'issues' && event !== 'push')) throw invalid()
  return { name, id, event }
}

function storage(cipher?: SecureCipher) {
  if (!cipher?.isEncryptionAvailable() || cipher.getSelectedStorageBackend?.() === 'basic_text') throw unavailable()
  return cipher
}

/** Unlike a bearer verifier, the HMAC key must be recoverable. Bind the ciphertext to this workflow. */
export function githubVerifier(cipher: SecureCipher | undefined, id: string, secret: unknown) {
  if (typeof secret !== 'string' || !/^[A-Za-z0-9_.~-]{32,128}$/.test(secret))
    throw new HostError('INVALID_REQUEST', 'Use a random webhook token of 32 to 128 letters and digits.')
  try {
    const encrypted = storage(cipher).encryptString(JSON.stringify({ id, secret }))
    const result = prefix + encrypted.toString('base64')
    if (open(cipher, id, result) !== secret) throw unavailable()
    return result
  } catch { throw unavailable() }
}

function open(cipher: SecureCipher | undefined, id: string, verifier: string) {
  try {
    const raw = storage(cipher).decryptString(Buffer.from(verifier.slice(prefix.length), 'base64'))
    const key = record(JSON.parse(raw))
    if (key.id !== id || typeof key.secret !== 'string') throw unavailable()
    return key.secret
  } catch { throw unavailable() }
}

export const isGitHubVerifier = (verifier: string) => verifier.startsWith(prefix)

export function authenticGitHub(cipher: SecureCipher | undefined, id: string, verifier: string, body: Buffer, signature: string) {
  if (!/^sha256=[0-9a-f]{64}$/.test(signature)) return false
  const expected = createHmac('sha256', open(cipher, id, verifier)).update(body).digest()
  return timingSafeEqual(expected, Buffer.from(signature.slice(7), 'hex'))
}

/** Headers aren't signed. Require evidence for the selected event and identity in the signed bytes. */
export function githubInput(config: WorkflowRepository, event: string, raw: unknown) {
  const payload = record(raw)
  const repo = record(payload.repository)
  if (repo.id !== Number(config.id) || typeof repo.full_name !== 'string' ||
      repo.full_name.toLowerCase() !== config.name.toLowerCase()) throw invalid()
  if (event === 'ping') return
  if (event !== config.event) throw invalid()
  if (event === 'issues') {
    const issue = record(payload.issue)
    if (typeof issue.number !== 'number' || !Number.isSafeInteger(issue.number) || issue.number < 1 ||
        typeof issue.title !== 'string' || !issue.title.trim() || issue.pull_request || typeof payload.action !== 'string') throw invalid()
    if (payload.action !== 'opened') return
    return JSON.stringify({ repository: config.name, event: 'issue opened', number: issue.number, title: issue.title.slice(0, 512) })
  }
  const { ref, after, deleted } = payload
  if (typeof ref !== 'string' || !/^refs\/(heads|tags)\/[^\s\x00-\x1f]{1,512}$/.test(ref) ||
      typeof after !== 'string' || !/^[a-f0-9]{40}$/.test(after) || typeof deleted !== 'boolean') throw invalid()
  if (deleted || !ref.startsWith('refs/heads/')) return
  return JSON.stringify({ repository: config.name, event: 'push', branch: ref.slice(11), commit: after })
}
