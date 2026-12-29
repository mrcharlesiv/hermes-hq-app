import test from 'node:test'
import assert from 'node:assert/strict'
import { ChatPublisher } from '../electron/chatPublisher'

const profile = 'otto'
const save = { kind:'sendSaved', profile, id:'submission' } as const
const upload = { kind:'upload', message:save.id,file:'one',state:'uploading' } as const
const page = { kind:'openingHistory' as const, profile, id:'open',sid:'same',rows:[] }

test('native upload, journal and page callbacks retain the dispatch socket, not the current socket', async () => {
  let socket = 1, authorized = true
  const publisher = new ChatPublisher(()=>authorized,()=>socket)
  const pending = (attempt:string) => publisher.run({profile,uploadAttempt:attempt}, async () => {
    await Promise.resolve()
    return [publisher.event(upload),publisher.event(save),publisher.event({...page})]
  })
  assert.equal(publisher.event(upload),undefined)
  assert.equal(publisher.event(save),undefined)
  // The journal notice is about this Mac, not about the socket. It keeps the
  // stamp of its own call; progress and pages of a replaced socket are dropped.
  const old = pending('old')
  socket++
  const [lostUpload,keptSave,lostPage] = await old
  assert.deepEqual([lostUpload,lostPage],[undefined,undefined])
  assert.deepEqual(keptSave && 'chatStamp' in keptSave && keptSave.chatStamp,{channel:publisher.channel,profile,cycle:0,attempt:'old',socket:1})
  const before = pending('before')
  publisher.event({kind:'usageChanged',profile,accounts:true})
  const [,afterAccount] = await before
  assert.deepEqual(afterAccount && 'chatStamp' in afterAccount && afterAccount.chatStamp,{channel:publisher.channel,profile,cycle:0,attempt:'before',socket:2})
  const [a,b] = await Promise.all([pending('first'),pending('second')])
  for (const [result,attempt] of [[a,'first'],[b,'second']] as const)
    for (const event of result) {
      assert.ok(event && 'chatStamp' in event)
      assert.deepEqual(event.chatStamp,{channel:publisher.channel,profile,cycle:1,attempt,socket})
    }
  const oldUser = pending('retired')
  authorized = false
  assert.deepEqual(await oldUser,[undefined,undefined,undefined])
  assert.throws(()=>pending('new'),/original gateway/)
  // Losing the admission must still be able to say that the socket is gone.
  assert.equal(publisher.event({kind:'connection',profile,state:'online'}),undefined)
  assert.equal(publisher.event({kind:'chat',profile,sid:'same',type:'message.delta',payload:{text:'Other account'}}),undefined)
  const gone = publisher.event({kind:'connection',profile,state:'offline'})
  assert.ok(gone && 'chatStamp' in gone && gone.chatStamp.channel === publisher.channel)
})
