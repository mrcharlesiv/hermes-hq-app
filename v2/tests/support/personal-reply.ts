import type { Fixture } from './fixture'

/** A completion frame alone does not establish a personal reply. Keep the
 * fictional stored page authoritative, like the real gateway's final row. */
export function personalReply(server: Fixture, run: string, text: string, profile = 'jasper', sid = profile + '-main') {
  const rows = server.threads.get(sid)!
  let row = rows.findLast(row => row.role === 'assistant' && row.admission_id === run)
  if (!row) {
    row = { role: 'assistant', row_kind: 'message', row_id: Math.max(0, ...rows.map(row => Number(row.row_id) || 0)) + 1,
      admission_id: run, text, timestamp: Date.now() / 1000 }
    rows.push(row)
  }
  return { persisted_turn: { final_assistant_row_id: row.row_id as number } }
}
