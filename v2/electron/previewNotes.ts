import { botRowPreview, quietPreview } from '../src/shared/chatPreview'

export type PreviewReason = 'absent' | 'quiet' | 'empty' | 'failed'
export function previewReason(raw?: unknown): PreviewReason | undefined {
  return typeof raw !== 'string' ? 'absent' : botRowPreview(raw) ? undefined : quietPreview(raw) ? 'quiet' : 'empty'
}

/** Counts only, scoped to one live Browse view; no timer or read is started. */
export class PreviewNotes {
  private seen = new Map<string, { line: string; at: number; again: boolean }>()
  constructor(private note: (line: string) => void, private now: () => number) {}
  report(id: string, reasons: PreviewReason[]) {
    const kinds: PreviewReason[] = ['absent', 'quiet', 'empty', 'failed']
    const line = 'missing previews ' + kinds.map(kind => kind + '=' + reasons.filter(reason => reason === kind).length).join(' ')
    const old = this.seen.get(id)
    if (old && (old.again || old.line === line || this.now() - old.at < 600_000)) return
    this.seen.set(id, { line, at: this.now(), again: !!old })
    this.note(line)
  }
}
