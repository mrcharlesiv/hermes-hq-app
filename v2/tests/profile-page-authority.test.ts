import { test } from 'node:test'
import assert from 'node:assert/strict'
import { Profiles } from '../electron/profiles'

for (const short of [{partial:true}, {has_more:true}, {complete:false}]) {
  test(`incomplete profiles.list cannot withdraw a tab or portrait: ${JSON.stringify(short)}`, async () => {
    const full = {profiles: [{name:'default'}, {name:'jasper'}]}
    let page: unknown = full
    const api = new Profiles(() => ({request: async () => page}) as never)
    await api.list()
    assert.equal(api.known('jasper'), true)
    page = {profiles:[{name:'default'}], ...short}
    await assert.rejects(api.list())
    assert.equal(api.known('jasper'), true)
    page = {profiles:[{name:'default'}]}
    await api.list()
    assert.equal(api.known('jasper'), false)
  })
}
