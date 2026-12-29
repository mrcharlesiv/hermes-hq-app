import assert from 'node:assert/strict'
import test from 'node:test'
import { displayText } from '../src/shared/displayContent'
import { toMessages } from '../src/shared/messages'
import { lastShownMessage } from '../src/shared/chatPreview'
import { notice } from './support/mixed-queue'
import { emptyThread, eventIn } from '../src/shared/messages'
import { searchMessages } from '../electron/sessionSearch'
import { mergeSentHistory, sentHistory } from '../src/shared/sentHistory'
import { mixedQueuePreviews } from '../electron/mixedQueuePreview'

const note = (ids: number[]) => `[Attached to this message: ${ids.map(n => `image ${n}`).join(', ')}]`
const refs = (n: number) => Array.from({length:n}, (_,i) => `@image:/fixture/${i+1}.png`).join('\n')
function row(text: string, n = 2, ids = ['send-a','send-b']) {
  return {row_kind:'message' as const,role:'user' as const,row_id:42,content:text+'\n\n'+refs(n),display_metadata:{submission_ids:ids,submission_id:ids[0]}}
}
const cases: [string,string,string,number][] = [
  ['two captions', `Blue\n${note([1])}\n\nGreen\n${note([2])}`, 'Blue\n\nGreen',2],
  ['three pictures', `Blue\n${note([1,2])}\n\nGreen\n${note([3])}`, 'Blue\n\nGreen',3],
  ['caption ending in a newline', `Blue\n\n${note([1])}\n\nGreen\n${note([2])}`, 'Blue\n\n\nGreen',2],
  ['unpictured middle', `Blue\n${note([1])}\n\nKeep this\n\nGreen\n${note([2])}`, 'Blue\n\nKeep this\n\nGreen',2],
  ['Polish emoji', `Żółty 🐈\n${note([1])}\n\nŁąka 🌿\n${note([2])}`, 'Żółty 🐈\n\nŁąka 🌿',2],
  ['empty caption', `\n${note([1])}\n\nGreen\n${note([2])}`, '\n\nGreen',2],
  ['literal terminal lines', `Blue\n${note([1])}\n${note([1])}\n\nGreen\n${note([2])}\n${note([2])}`, `Blue\n${note([1])}\n\nGreen\n${note([2])}`,2],
  ['literal inside caption', `Explain ${note([1])}\nNext line\n${note([1])}\n\nGreen\n${note([2])}`, `Explain ${note([1])}\nNext line\n\nGreen`,2],
]
for (const [name,text,expected,n] of cases) test(`attached notes: ${name} through history and preview`, () => {
  const source = row(text,n)
  const before = JSON.stringify(source)
  const message = toMessages([source])[0]
  assert.equal(message.text, expected.trim())
  assert.equal(message.files?.length,n)
  assert.equal(lastShownMessage([message],true)?.text,expected.trim())
  assert.equal(JSON.stringify(source),before)
  assert.equal(toMessages([JSON.parse(before)])[0].text,expected.trim())
})
for (const [name,source] of [
  ['ordinary literal',row(`Blue\n${note([1])}`,1,['send-a'])],
  ['missing ids',row(`Blue\n${note([1])}\n\nGreen\n${note([2])}`,2,[])],
  ['gap',row(`Blue\n${note([1])}\n\nGreen\n${note([3])}`)],
  ['count mismatch',row(`Blue\n${note([1])}\n\nGreen\n${note([2])}`,3)],
  ['non-image',row(`Blue\n${note([1])}\n\nGreen\n${note([2])}\n@file:/fixture/report.pdf`)],
  ['nonterminal',row(`Blue\n${note([1])}\nmore\n\nGreen\n${note([2])}`)],
] as const) test(`attached notes preserve ${name}`, () => assert.equal(displayText(source),source.content))

test('attached notes remove only generated terminal lines, not a quoted whole line', () => {
  const text = `Blue\n${note([1])}\nKeep the quoted line\n${note([1])}\n\nGreen\n${note([2])}`
  assert.equal(toMessages([row(text)])[0].text,`Blue\n${note([1])}\nKeep the quoted line\n\nGreen`)
})

test('attached notes: flattened HTTP image placeholders do not obscure the final note', () => {
  const source = row(`Blue\n${note([1])}\n\nGreen\n${note([2])}`)
  source.content += '\n[image]\n[image]'
  assert.equal(toMessages([source])[0].text,'Blue\n\nGreen')
})

for (const internalFirst of [false,true]) test(`attached notes: mixed notification / internalFirst=${internalFirst}`, () => {
  const asks = [`[User message]\nBlue\n${note([1])}`,`[User message]\nGreen\n${note([2])}`]
  const alert = '[Internal notification, not user input]\n'+notice
  const text = (internalFirst ? [alert,...asks] : [asks[0],alert,asks[1]]).join('\n\n')
  const source = row(text)
  const messages = toMessages([source])
  assert.equal(messages[0].role,'user')
  assert.equal(messages[0].text,'Blue\n\nGreen')
  assert.equal(messages[0].files?.length,2)
  assert.equal(messages[1].role,'note')
  assert.equal(messages.length,2)
})

test('attached notes: both local sends yield to one pooled stored identity', () => {
  const base = {...emptyThread('otto','sample'),sid:'sample',generation:3}
  const sent = sentHistory(base,'owner',100)
  const previous = {...base, rows:['send-a','send-b'].map((id,i) => ({
    id,role:'user' as const,text:i ? 'Green' : 'Blue',time:100+i,sent,
  }))}
  const stored = toMessages([row(`Blue\n${note([1])}\n\nGreen\n${note([2])}`)])
  const merged = mergeSentHistory(previous,{...base,rows:stored},'owner')
  assert.deepEqual(merged.map(m => m.id),['row:42'])
  assert.equal(merged[0].text,'Blue\n\nGreen')
})

test('attached notes: list snippets are verified against owning history, not cut by shape', async () => {
  const text = `Blue\n${note([1])}\n\nGreen\n${note([2])}`
  const source = row(text)
  const list = {scope:'stored' as const,sessions:[{id:'sample',session_id:'sample',title:'Paper',source:'gui',started_at:1,message_count:1,running:false,preview:source.content.slice(0,55)}]}
  const result = await mixedQueuePreviews(list,async () => [source])
  assert.equal(result.sessions[0].preview,'Blue\n\nGreen')
  const literal = await mixedQueuePreviews(list,async () => [row(text,2,[])])
  assert.equal(literal.sessions[0].preview,list.sessions[0].preview)
})

test('attached notes: indexed bookkeeping is not a visible search hit', async () => {
  const source = row(`Blue\n${note([1])}\n\nGreen\n${note([2])}`)
  const list = async () => ({scope:'stored' as const,sessions:[{id:'sample',session_id:'sample',title:'Paper',source:'gui',started_at:1,message_count:1,running:false}]})
  const service = async (call:{path:string}) => call.path.endsWith('/messages')
    ? {session_id:'sample',messages:[source]} : {results:[{session_id:'sample'}]}
  assert.deepEqual((await searchMessages(service,list,{profile:'otto',query:'Attached to this message'})).matches,[])
  assert.equal((await searchMessages(service,list,{profile:'otto',query:'Green'})).matches[0]?.excerpt,'Blue Green')
})

test('attached notes: core batch start is deferred, history supplies the proven row', () => {
  const chat = {...emptyThread('otto','sample'),sid:'sample'}
  const live = eventIn(chat,{kind:'chat',profile:'otto',sid:'sample',type:'message.start',run:'run-sample',seq:1,
    payload:{user_prompt_deferred:true,user_prompt_batch:true,user_submission_id:'send-a'}})
  assert.ok(live.running)
  assert.ok(live.rows.every(message => !message.text.includes('[Attached to this message:')))
  const snapshot = {messages:[row(`Blue\n${note([1])}\n\nGreen\n${note([2])}`)],inflight:null,running:true}
  assert.equal(toMessages(snapshot.messages)[0].text,'Blue\n\nGreen')
})
