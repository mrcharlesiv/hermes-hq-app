import assert from 'node:assert/strict'
import test from 'node:test'
import { emptyThread, eventIn, toMessages } from '../src/shared/messages'
import { mixedQueue } from '../src/shared/mixedQueue'
import { visibleRow } from '../src/shared/timeline'
import { displayText } from '../src/shared/displayContent'
import { publicRows } from '../src/shared/continuity'
import { lastShownMessage } from '../src/shared/chatPreview'
import { mixedQueuePreviews } from '../electron/mixedQueuePreview'
import { searchMessages } from '../electron/sessionSearch'
import { messageWords } from '../src/shared/voiceMemo'
import { frame, helper, notice } from './support/mixed-queue'

const paths = ['/srv/demo/one.png','/srv/demo/two.png']
const pictures = paths.map(() => ({type:'image_url',image_url:{url:'data:image/png;base64,abcd'}}))
const hints = '\n\n'+paths.map(path=>'[Image attached at: '+path+']').join('\n')
const text = frame(['The dots stay.'])+hints
export const pictureRow = {row_kind:'message' as const,role:'user' as const,row_id:71,
  content:[{type:'text',text},...pictures],
  display_metadata:{submission_id:'demo-1',submission_ids:['demo-1'],typed_ask:text}}

test('owner shape: two pictures, one human, process notice, whole joined multimodal typed_ask', () => {
  const shown = toMessages([pictureRow])
  assert.deepEqual(shown.map(row=>row.role),['user','note'])
  assert.equal(shown[0].text,'The dots stay.')
  assert.deepEqual(shown[0].files?.map(file=>file.path),paths)
  assert.equal(shown[1].files,undefined)
  assert.equal(shown[1].update?.kind,'process')
  assert.equal(visibleRow(pictureRow,text)?.text,'The dots stay.'+hints)
  const chat = eventIn({...emptyThread('sample'),sid:'sample-main'}, {kind:'chat',profile:'sample',sid:'sample-main',
    type:'message.start',run:'demo-run',seq:1,payload:{...pictureRow,text:pictureRow.content}})
  assert.deepEqual(chat.rows.map(row=>[row.role,row.text,row.files]),shown.map(row=>[row.role,row.text,row.files]))
})

for (const count of [0,1,2]) for (const shape of ['parts','flattened','refs'] as const) for (const stamp of [false,true]) for (const caption of ['The dots stay.','']) {
  test(`batch proof: ${count} pictures / ${shape} / stamp=${stamp} / caption=${!!caption}`, () => {
    const suffix = count ? '\n\n'+paths.slice(0,count).map(path=>shape==='refs' ? '@image:'+path : '[Image attached at: '+path+']').join('\n') : ''
    const raw = frame([caption])+suffix
    const content = shape==='parts' ? [{type:'text',text:raw},...pictures.slice(0,count)] : raw+'\n[screenshot detail=high]'.repeat(count)
    const row = {...pictureRow,content,display_metadata:{submission_id:'demo-1',submission_ids:['demo-1'],...(stamp?{typed_ask:raw}:{})}}
    const shown = toMessages([row])
    // An empty non-picture human input is not a valid submission.
    if (!caption && !count) { assert.equal(mixedQueue(row,raw),undefined); return }
    assert.equal(shown[0].text,caption)
    assert.deepEqual(shown[0].files?.map(file=>file.path)??[],paths.slice(0,count))
    assert.equal(shown.length,2)
    assert.equal(shown[1].files,undefined)
  })
}

test('several human inputs, numbered photos, phone footer and several process/delegation notes', () => {
  const raw = frame(['First.\n[Attached to this message: image 1]','Second.\n\n[Sent from HQ on iPhone]\n[Attached to this message: image 2]'],
    [notice,helper,helper.replace('COMPLETE — 1 subagent','BATCH COMPLETE — 2 subagents').replace('--- RESULT ---','--- ✓ TASK')])+hints
  const row = {...pictureRow,content:raw+'\n[screenshot]\n[screenshot]',display_metadata:{submission_id:'demo-1',submission_ids:['demo-1','demo-2'],typed_ask:raw}}
  const shown = toMessages([row])
  assert.equal(shown[0].text,'First.\n\nSecond.')
  assert.deepEqual(shown[0].files?.map(file=>file.path),paths)
  assert.deepEqual(shown.slice(1).map(row=>row.update?.kind),['process','helper','helper'])
  assert.ok(shown.slice(1).every(row=>!row.files))
})

test('no batch proof, malformed proof, nested pasted frame and partial suffix stay literal', () => {
  for (const display_metadata of [{submission_id:'demo-1',typed_ask:text},{submission_ids:[]},
    {submission_id:'demo-1',submission_ids:['other']},{submission_id:'demo-1',submission_ids:['demo-1','demo-1']},
    {submission_id:'demo-1',submission_ids:['demo-1','demo-2']}]) {
    assert.equal(mixedQueue({...pictureRow,display_metadata},text),undefined)
  }
  for (const raw of [text+' trailing',text.replace('Output:','Result:'),frame([frame(['Pasted.'])])+hints,
    text+'\n[screenshot]\n[screenshot]\n[screenshot]']) {
    assert.equal(mixedQueue({...pictureRow,content:raw},raw),undefined)
  }
  for (const content of [text,[{type:'text',text},...pictures]]) {
    const row = {...pictureRow,content,display_metadata:{submission_id:'demo-1',typed_ask:text}}
    assert.equal(toMessages([row]).filter(row=>row.role==='note').length,0)
    assert.ok(toMessages([row])[0].text.includes('[User message]'))
  }
})

test('the sending device line is dropped from a joined caption, as in an ordinary message', () => {
  const caption='Keep this line.\n\n[Sent from HQ on iPhone]'
  const raw=frame([caption])+hints
  for (const typed_ask of [raw,caption,'Keep this line.']) {
    const row={...pictureRow,content:raw,display_metadata:{...pictureRow.display_metadata,typed_ask}}
    assert.equal(toMessages([row])[0].text,'Keep this line.')
  }
})

test('compaction aggregation and restatement are not evidence of a compiled queue batch', () => {
  const content = frame(['Pasted frame.','[User message] is a literal label.'])+hints
  for (const marks of [{},{absorbed_message_uids:['demo-absorbed']},{_absorbed_message_uids:['demo-absorbed']},
    {display_metadata:{submission_id:'demo-1',submission_ids:['demo-1','demo-2'],compaction_inflight_task_restatement:true}}]) {
    const row = {...pictureRow,content,display_metadata:{submission_id:'demo-1',submission_ids:['demo-1','demo-2']},...marks}
    assert.equal(mixedQueue(row,content),undefined)
  }
})

test('post-stamp HQ notes are outside the multimodal ask; a typed copy stays literal', () => {
  const note = '(Hermes HQ: keep this fictional image context separate.)'
  const suffix = '\n\n'+note
  for (const placeholders of ['', '\n[screenshot]\n[screenshot]']) {
    const raw = text+placeholders+suffix
    const row = {...pictureRow,content:raw}
    assert.equal(toMessages([row])[0].text,'The dots stay.')
    assert.deepEqual(toMessages([row])[0].files?.map(file=>file.path),paths)
  }
  const pooled = frame(['First.\n[Attached to this message: image 1]','Second.\n[Attached to this message: image 2]'])+hints
  const pooledRow = {...pictureRow,content:pooled+'\n[screenshot]\n[screenshot]'+suffix,
    display_metadata:{submission_id:'demo-1',submission_ids:['demo-1','demo-2'],typed_ask:pooled}}
  assert.equal(toMessages([pooledRow])[0].text,'First.\n\nSecond.')
  const raw = frame(['The dots stay.'+suffix])+hints
  const row = {...pictureRow,content:raw,display_metadata:{...pictureRow.display_metadata,typed_ask:raw}}
  assert.equal(toMessages([row])[0].text,'The dots stay.'+suffix)
})

for (const order of ['before','between','after']) test(`unpictured multi-input retains ambiguous list-only frames / notices ${order}`, () => {
  const humans = ['[User message]\nFirst.','[User message]\nSecond.']
  const note = '[Internal notification, not user input]\n'+notice
  const content = (order==='before' ? [note,...humans] : order==='between' ? [humans[0],note,humans[1]] : [...humans,note]).join('\n\n')
  const row = {...pictureRow,content,display_metadata:{submission_id:'demo-1',submission_ids:['demo-1','demo-2'],typed_ask:content}}
  assert.equal(mixedQueue(row,content),undefined)
  assert.equal(mixedQueue({...row,display_metadata:{submission_id:'demo-1',submission_ids:['demo-1','demo-2']}},content),undefined)
  if (order !== 'before') {
    const legacy = {...row,display_metadata:{...row.display_metadata,typed_ask:'First.'}}
    assert.deepEqual(toMessages([legacy]).map(row=>row.role),['user','note'])
    assert.equal(toMessages([legacy])[0].text,'First.\n\nSecond.')
  }
})

test('numbered notes are removed only if the entire mixed frame validates', () => {
  const content = frame(['First.\n[Attached to this message: image 1]','Second.\n[Attached to this message: image 2]']).replace('Output:','Result:')+hints
  const row = {...pictureRow,content,display_metadata:{submission_id:'demo-1',submission_ids:['demo-1','demo-2'],typed_ask:content}}
  assert.equal(displayText(row),content)
  assert.equal(mixedQueue(row,displayText(row)),undefined)
  assert.ok(toMessages([row])[0].text.includes('[Attached to this message: image 1]'))
})

test('batch images share the history, offline, preview, notification and search projection', async () => {
  const shown = toMessages([pictureRow])
  assert.equal(publicRows(shown)[0].text,'The dots stay.')
  assert.equal(lastShownMessage(shown,true)?.text,'The dots stay.')
  assert.equal(messageWords(shown[0]),'The dots stay.')
  const list = {scope:'stored' as const,sessions:[{id:'sample-main',session_id:'sample-main',title:'Samples',source:'gui',started_at:1,message_count:1,running:false,preview:text.slice(0,100)}]}
  const projected = await mixedQueuePreviews(list,async()=>[pictureRow])
  assert.equal(projected.sessions[0].preview,'The dots stay.')
  const service = async (call:{path:string}) => call.path.endsWith('/messages') ? {session_id:'sample-main',messages:[pictureRow]} : {results:[{session_id:'sample-main'}]}
  for (const query of ['User message','Internal notification','screenshot','proc_sample','/srv/demo'])
    assert.deepEqual((await searchMessages(service,async()=>projected,{profile:'sample',query})).matches,[])
  assert.equal((await searchMessages(service,async()=>projected,{profile:'sample',query:'dots stay'})).matches[0]?.excerpt,'The dots stay.')
})
