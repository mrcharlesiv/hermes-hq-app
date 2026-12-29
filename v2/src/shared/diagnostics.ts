export type DiagnosticRow = { label: string; value: string; args?: string[]; raw?: string }
export type DiagnosticSection = {
  title: string
  rows: DiagnosticRow[]
  list?: { title: string; rows: DiagnosticRow[]; empty: string }
}
export type ErrorGroup = { message: string; count: number; at?: number }
export type DiagnosticReport = { kind: string; at: number; text: string }
export type DiagnosticsView = {
  sections: DiagnosticSection[]
  errors: ErrorGroup[]
  earlier: ErrorGroup[]
  reports: DiagnosticReport[]
  crashes: number
  lastCrash?: number
  /** `performance` is left out where nothing can be sent (OpenClaw). */
  logging: { detailed: boolean; performance?: boolean }
  /** What Copy Diagnostics copies: the same rows, redacted line by line, with the gateway's address left out. */
  text: string
}
export const viewingReasons = ['visible', 'covered', 'no focus', 'not online', 'no owner', 'not ready', 'stopped'] as const
export type ViewingReason = (typeof viewingReasons)[number]

export type DiagnosticsRequest =
  | { action: 'read' | 'share' | 'save' | 'mark' }
  | { action: 'logging'; detailed?: boolean; performance?: boolean }
  | { action: 'viewing'; state: 'start' | 'stop'; reason: ViewingReason }
  | { action: 'error'; message: string }
export type DiagnosticsOps = { diagnostics: [DiagnosticsRequest, DiagnosticsView | undefined] }
