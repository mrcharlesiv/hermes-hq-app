// Count raw stored rows, including tool calls and results, not rendered bubbles.
export function workingTurn(length: number, internal: boolean, text = 'Final answer') {
  const steps = Array.from({ length: (length - 2) / 2 }, (_, n) => [
    { role: 'assistant', content: '', tool_calls: [{ id: 'tool-' + n, type: 'function',
      function: { name: 'read_file', arguments: '{}' } }] },
    { role: 'tool', content: 'fictional ledger', tool_call_id: 'tool-' + n, name: 'read_file' },
  ]).flat()
  const trigger = internal ? { role: 'user', display_kind: 'internal_notification', platform_message_id: 'bot:0f1e2d3c',
    content: 'Message from 🤖 Herald (@herald): Please confirm the fictional seed order.' }
    : { role: 'user', content: 'Check the garden.' }
  return [trigger, ...steps, { role: 'assistant', content: text }].map((r, i) =>
    ({ ...r, text: r.content, row_id: i + 3, timestamp: 30 + i }))
}

export function storedTurn(length: number, internal: boolean) {
  const rows = [...workingTurn(2, false, 'Earlier answer').map((r, i) => ({ ...r, row_id: i + 1, timestamp: 10 + i })),
    ...workingTurn(length, internal)]
  return (sid: string, p: Record<string, unknown>) => {
    const end = Number(p.cursor ?? rows.length), start = Math.max(0, end - Number(p.limit))
    return { session_id: sid, rows: rows.slice(start, end), next_cursor: start ? String(start) : null, reset: !p.cursor }
  }
}
