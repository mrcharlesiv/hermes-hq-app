// Carry only fixed diagnostic tags across error translation. Never attach the
// original exception, URL, stack, headers, response or a free-form code.
const tags = new WeakMap<Error, string>()
const codes = new Set([
  'ECONNRESET', 'ECONNREFUSED', 'ECONNABORTED', 'EPIPE', 'ETIMEDOUT', 'EAI_AGAIN', 'ENOTFOUND',
  'EHOSTUNREACH', 'ENETUNREACH', 'EHOSTDOWN', 'EADDRNOTAVAIL', 'EMFILE', 'ENFILE', 'ENOBUFS', 'EPERM',
  'UND_ERR_SOCKET', 'UND_ERR_CONNECT_TIMEOUT', 'UND_ERR_HEADERS_TIMEOUT', 'UND_ERR_BODY_TIMEOUT',
  'UND_ERR_ABORTED', 'UND_ERR_RES_CONTENT_LENGTH_MISMATCH', 'UND_ERR_HEADERS_OVERFLOW', 'ABORT_ERR',
  'CERT_HAS_EXPIRED', 'ERR_TLS_CERT_ALTNAME_INVALID', 'UNABLE_TO_VERIFY_LEAF_SIGNATURE',
  'UNABLE_TO_GET_ISSUER_CERT_LOCALLY', 'SELF_SIGNED_CERT_IN_CHAIN', 'ERR_SSL_WRONG_VERSION_NUMBER',
  'ERR_CONNECTION_RESET', 'ERR_CONNECTION_CLOSED', 'ERR_CONNECTION_ABORTED', 'ERR_CONNECTION_REFUSED',
  'ERR_NETWORK_CHANGED', 'ERR_HTTP2_PROTOCOL_ERROR', 'ERR_ABORTED', 'ERR_TIMED_OUT', 'ERR_FAILED',
  'ERR_INSUFFICIENT_RESOURCES', 'ERR_PROXY_CONNECTION_FAILED', 'ERR_TUNNEL_CONNECTION_FAILED',
  'ERR_NAME_NOT_RESOLVED', 'ERR_INTERNET_DISCONNECTED', 'Z_DATA_ERROR', 'Z_BUF_ERROR',
])
export function httpFailure(error: unknown) {
  return error instanceof Error ? tags.get(error) ?? '' : ''
}
export function trackFailure<T extends Error>(
  error: T, cause: unknown, stage: 'fetch' | 'body' | 'request' | 'admission' | 'refresh',
  hint?: 'STALE' | 'ABORTED' | 'TIMEOUT' | 'INVALID_JSON' | 'TOO_LARGE' | 'REVOKED' | 'SAVE' | number,
) {
  const prior = httpFailure(cause)
  if (prior) {
    tags.set(error, prior)
    return error
  }
  const kind = cause instanceof Error && ['AbortError', 'TimeoutError', 'SyntaxError', 'TypeError', 'RangeError'].includes(cause.name)
    ? cause.name : hint === 'INVALID_JSON' || hint === 'TOO_LARGE' ? 'GatewayHttpError' : 'Error'
  let code = typeof hint === 'number' ? (Number.isInteger(hint) && hint >= 100 && hint <= 599 ? `HTTP_${hint}` : undefined) : hint
  // Node fetch wraps socket errors in TypeError.cause. Chromium sometimes
  // supplies just net::ERR_…; accept only an exact match to a known constant.
  let source = cause
  for (let i = 0; !code && i < 5 && source && typeof source === 'object'; i++) {
    const e = source as { code?: unknown; message?: unknown; cause?: unknown; errors?: unknown }
    const raw = typeof e.code === 'string' ? e.code : typeof e.message === 'string' && e.message.startsWith('net::') ? e.message.slice(5) : ''
    if (codes.has(raw)) code = raw
    source = e.cause ?? (Array.isArray(e.errors) ? e.errors[0] : undefined)
  }
  tags.set(error, `stage=${stage} class=${kind} code=${code || 'UNKNOWN'}`)
  return error
}
