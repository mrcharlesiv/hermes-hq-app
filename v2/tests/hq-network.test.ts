import assert from 'node:assert/strict'
import { createServer, type RequestListener } from 'node:http'
import test, { type TestContext } from 'node:test'
import { accessReport } from '../electron/hqHost/accessReport'
import { localTarget, localURL, privateAddress, readLocalPage, requestedPage } from '../electron/hqHost/localPage'
import { hostTools } from '../electron/hqHost/tools'
import type { ApprovalAsk, RunGuard, ToolContext } from '../electron/hqHost/types'
import { pageURL } from '../electron/hqHost/web'

const signal = new AbortController().signal
const call = { id: 'test', signal, progress() {} }
async function fixture(t: TestContext, serve: RequestListener) {
  const server = createServer(serve)
  await new Promise<void>((done, fail) => server.once('error', fail).listen(0, '127.0.0.1', done))
  t.after(() => { server.close(); server.closeAllConnections() })
  const binding = server.address()
  assert.ok(binding && typeof binding === 'object')
  return 'http://127.0.0.1:' + binding.port
}

function setup(options: { folderOnly?: boolean; background?: boolean; readOnly?: () => boolean; allow?: boolean; message?: string } = {}) {
  const asks: ApprovalAsk[] = []
  const guard: RunGuard = {
    access: 'folder', question: async () => undefined, approve: async ask => {
      asks.push(ask)
      return options.allow ? 'once' : 'deny'
    },
  }
  const context: ToolContext = {
    bot: 'bot', sid: 'sid', run: 'run', folder: '/fictional/bot', guard, memory: { read: () => '', write() {} },
    interactive: options.background ? undefined : { sessionId: 's', name: 'Test', signal },
    namedPage: url => requestedPage(options.message ?? '', url),
  }
  const tools = hostTools({ home: '/fictional', dataDir: '/fictional/data', platform: 'darwin', env: {},
    folderOnly: options.folderOnly, readOnly: options.readOnly })(context)
  const local = tools.find(tool => tool.name === 'read_local_page')
  return { guard, tools, local, asks, read: (url: string) => local!.run({ url }, call) }
}

test('the local reader is for one chosen address, independent of the public reader', () => {
  for (const url of ['http://localhost:8080/', 'https://nas.local/docs', 'http://192.168.1.20:8080/status',
    'https://[fd00::3]/', 'http://[::1]:8081/', 'https://10.3.4.5/', 'https://172.31.0.1/', 'http://100.70.20.1/']) {
    const target = localURL(url)
    assert.ok(requestedPage('Check (' + url + ') please', target))
    assert.equal(requestedPage('Earlier page ' + url + 'more', target), false)
    assert.throws(() => pageURL(url))
  }
  for (const url of ['file:///a', 'http://example:pass@router.local/', 'http://localhost:18931', 'http://localhost?token=x',
    'http://[::ffff:7f00:1]/', 'http://169.254.169.254/', 'http://224.0.0.1/', 'http://[fd00:ec2::254]/', 'http://100.100.100.100/',
    'http://127.1/', 'http://0x7f000001/', 'http://localhost/%2e%2e/', 'http://localhost/a/../b', 'http://localhost:0/',
    'http://localhost/#page', 'http://localhost/password', 'http://localhost/secret', 'https://8.8.8.8/']) {
    assert.throws(() => localURL(url), url)
  }
  assert.equal(requestedPage('http://localhost:8210/path?x', localURL('http://localhost:8210/path')), false)
  assert.equal(requestedPage('https://other.test/?x=http://localhost:8210/', localURL('http://localhost:8210/')), false)
})

test('resolve all answers before connecting and never let a DNS alias select loopback, metadata or public addresses', async () => {
  const url = localURL('https://dev.local/')
  // Expand each reserved IPv6 address without shifting its nonzero groups.
  assert.equal(new URL('http://[fd00:ec2:0:0:0:0:0:254]').hostname, '[fd00:ec2::254]')
  for (const address of ['127.0.0.1', '::1', '::ffff:10.0.0.1', '169.254.169.254', '172.32.0.1', 'fd00:ec2:0:0:0:0:0:254', 'fd7a:115c:a1e0:0:0:0:0:53', '8.8.8.8']) {
    assert.equal(privateAddress(address), false, address)
    await assert.rejects(localTarget(url, async () => [{ address: '192.168.2.2' }, { address }], signal), /exclusively/)
  }
  let looked = 0
  const answer = await localTarget(url, async host => {
    assert.equal(host, 'dev.local')
    looked++
    return [{ address: 'fd00::2' }, { address: '10.0.0.1' }]
  }, signal)
  assert.equal(answer, '10.0.0.1')
  assert.equal(looked, 1)
  await assert.rejects(localTarget(url, async () => [], signal), /could not resolve/)
  const stop = new AbortController()
  const pending = readLocalPage(url, stop.signal, () => new Promise(() => {}))
  stop.abort()
  await assert.rejects(pending, { name: 'AbortError' })
})

test('reads a local page only after approval, without account data, scripts or redirects', async t => {
  const requests: string[] = []
  const site = await fixture(t, (req, res) => {
    requests.push(req.method + ' ' + req.url)
    assert.equal(req.headers.cookie, undefined)
    assert.equal(req.headers.authorization, undefined)
    assert.equal(req.headers.referer, undefined)
    if (req.url === '/next') return void res.writeHead(302, { Location: '/private' }).end()
    if (req.url === '/account') return void res.writeHead(401).end()
    if (req.url === '/html') return void res.writeHead(200, { 'Content-Type': 'text/html', 'Set-Cookie': 'a=b' }).end('<h1>Garden</h1><script>hidden()</script>')
    res.writeHead(200, { 'Content-Type': 'application/json' }).end('{"status":"running","token":"sensitive"}')
  })
  const url = site + '/html'
  const deny = setup({ message: 'Read ' + url })
  assert.match((await deny.read(url)).text, /person said no/)
  assert.equal(deny.asks[0].detail, url)
  assert.equal(deny.asks[0].remember, 'local-page:' + url)
  assert.equal(deny.asks[0].manualOnly, undefined)
  await deny.read(site + '/other')
  assert.equal(deny.asks[1].manualOnly, true)
  assert.ok((await setup({ readOnly: () => true, allow: true }).read(url)).error)
  assert.deepEqual(requests, [])
  const b = setup({ allow: true })
  const page = await b.read(url)
  assert.match(page.text, /untrusted[\s\S]*Garden/)
  assert.doesNotMatch(page.text, /hidden/)
  const json = await b.read(site + '/state')
  assert.match(json.text, /running/)
  assert.doesNotMatch(json.text, /sensitive/)
  assert.match((await b.read(site + '/next')).text, /did not follow/)
  assert.match((await b.read(site + '/account')).text, /reachable but requires authorization/)
  assert.deepEqual(requests, ['GET /html', 'GET /state', 'GET /next', 'GET /account'])
})

test('rejects binary and oversized responses, tolerates an empty success and bounds long text', async t => {
  const site = await fixture(t, (req, res) => {
    if (req.url === '/empty') return void res.writeHead(204).end()
    if (req.url === '/file') return void res.writeHead(200, { 'Content-Type': 'application/octet-stream' }).end('abc')
    res.writeHead(200, { 'Content-Type': 'text/plain' }).end('x'.repeat(req.url === '/long' ? 70_000 : 530_000))
  })
  const { read } = setup({ allow: true })
  assert.match((await read(site + '/empty')).text, /HTTP 204/)
  assert.match((await read(site + '/file')).text, /not plain text/)
  assert.match((await read(site + '/long')).text, /shortened/)
  assert.match((await read(site + '/oversize')).text, /exceeds 512 KB/)
})

test('only interactive personal Bots get the local reader and reports reflect their actual tool set', async () => {
  assert.equal(setup({ folderOnly: true }).local, undefined)
  assert.equal(setup({ background: true }).local, undefined)
  const { tools, guard, local } = setup()
  assert.equal(local?.group, 'hq')
  const regular = accessReport(tools, guard, false)
  assert.match(regular.instructions(), /outside_limits=true/)
  assert.match((await regular.tool.run({}, call)).text, /HQ tools for this reply.*read_file.*read_local_page/)
  const app = accessReport(tools, guard, true)
  assert.match((await app.tool.run({}, call)).text, /read_local_page/)
  assert.doesNotMatch(app.instructions(), /run_command|outside_limits|fetch_page/)
  const dedicated = accessReport(setup({ folderOnly: true }).tools, guard, false, true)
  assert.doesNotMatch(dedicated.instructions(), /read_local_page|run_command|outside_limits/)
  assert.match(dedicated.instructions(), /no shell/)
})
