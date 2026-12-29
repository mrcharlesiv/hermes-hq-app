import assert from 'node:assert/strict'
import test from 'node:test'
import { publicRows } from '../src/shared/continuity'
import { emptyThread } from '../src/shared/messages'
import { joinsPrevious } from '../src/shared/chat-steps'
import { quoteSubmission, compactQuoteIndices } from '../src/shared/quoteProvenance'
import { quoteCandidates } from '../src/shared/selectionQuotes'
import { mergeSentHistory, sentHistory } from '../src/shared/sentHistory'
import type { Message, Thread } from '../src/shared/types'

// Composition seam: neither durable quote policy nor history ownership may win
// over the other when both are attached to the same accepted, joined message.
test('combined looks preserve quote provenance and sent ownership through joined offline rows and repeated recovery', () => {
  const owner='fictional-looks-owner'
  const thread:Thread={...emptyThread('jasper','proof'),sid:'proof',storedId:'stored-proof',generation:3}
  const text='> A fictional linen sample.\n\nUse this sample.'
  const id=quoteSubmission('00000000-0000-4000-8000-000000000001',text,quoteCandidates(text))
  const first:Message={id:'first',role:'user',text:'Keep the draft.',time:100}
  const accepted:Message={id:'accepted',role:'user',text,time:101,run:'run-proof',roomThread:'room-proof',
    quoteSubmission:id,sent:sentHistory(thread,owner,100)}
  assert.equal(joinsPrevious(accepted,first),true)
  const cached=publicRows([first,accepted])
  assert.equal(joinsPrevious(cached[1],cached[0]),true)
  assert.deepEqual(compactQuoteIndices(cached[1]),[0])
  assert.deepEqual(cached[1].sent,accepted.sent)
  assert.equal(cached[1].run,accepted.run)
  assert.equal(cached[1].roomThread,accepted.roomThread)
  const resumed=mergeSentHistory({...thread,rows:cached,cachedAt:1,generation:0},thread,owner)
  assert.equal(resumed.filter(row=>row.id==='accepted').length,1)
  assert.deepEqual(compactQuoteIndices(resumed.find(row=>row.id==='accepted')!),[0])
  const again=mergeSentHistory({...thread,rows:resumed},thread,owner)
  assert.deepEqual(again,resumed)
  assert.deepEqual(mergeSentHistory({...thread,rows:cached},thread,'another-fictional-owner'),[])
  const handwritten={...accepted,quoteSubmission:quoteSubmission('00000000-0000-4000-8000-000000000002',text)}
  const literal=publicRows([first,handwritten])[1]
  assert.deepEqual(compactQuoteIndices(literal,[{role:'assistant',text:'A fictional linen sample.'}]),[])
  assert.deepEqual(literal.sent,accepted.sent)
})
