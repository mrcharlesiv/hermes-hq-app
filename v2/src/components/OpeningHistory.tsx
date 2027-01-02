import { QuoteText } from './CompactQuote'
import { MarkdownBody } from './Message'
import { compactQuoteIndices } from '../shared/quoteProvenance'
import type { Message } from '../shared/types'
import { Spinner } from './ui'

// Not an attached conversation. No actions, file grants, commands or read reports.
export function OpeningHistory({ rows, formatted }: { rows?: Pick<Message, 'role' | 'text'>[]; formatted?: boolean }) {
  if (!rows?.length) return <div className="empty-state"><Spinner size={22} /></div>
  return rows.map((row, i) => (
    <div key={i} className={'message ' + row.role} aria-busy="true">
      <div className="bubble-line">
        <div className="bubble">
          <div className={formatted && row.role === 'assistant' ? 'markdown' : 'user-content'}>
            {row.role === 'user'
              ? <QuoteText text={row.text} compact={compactQuoteIndices(row, rows.slice(0, i))} />
              : formatted ? <MarkdownBody text={row.text} inert="opening" /> : row.text}
          </div>
        </div>
      </div>
    </div>
  ))
}
