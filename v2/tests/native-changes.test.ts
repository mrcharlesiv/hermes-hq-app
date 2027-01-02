import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import test from 'node:test'

const windows = { skip: process.platform === 'win32' && 'The iPhone app is assembled on a Mac or Linux' }
const patch = (from: string, to: string) =>
  `--- a/App/A.swift\n+++ b/App/A.swift\n@@ -1 +1 @@\n-${from}\n+${to}\n`

function assemble(files: Record<string, string>, mobile = true) {
  mkdirSync('release', { recursive: true })
  const root = mkdtempSync(resolve('release/changes-test-'))
  try {
    for (const [name, text] of Object.entries({ 'src/App/A.swift': 'one\n', ...files })) {
      mkdirSync(dirname(join(root, name)), { recursive: true })
      writeFileSync(join(root, name), text)
    }
    const code = `import sys;from pathlib import Path;sys.path.insert(0,'scripts');import workspace as w;r=Path(sys.argv[1]);w.apply_changes(r/'src',${mobile ? 'True' : 'False'},r/'changes')`
    const { status, stderr } = spawnSync('python3', ['-B', '-c', code, root], { encoding: 'utf8' })
    const read = (name: string) =>
      existsSync(join(root, 'src', name)) ? readFileSync(join(root, 'src', name), 'utf8') : undefined
    return { status, stderr, a: read('App/A.swift'), b: read('App/New/B.swift') }
  } finally {
    rmSync(root, { recursive: true })
  }
}

test('changes go on by date, with new files, for the right app', windows, () => {
  const files = {
    'changes/README.md': 'Guide',
    'changes/2027-01-02-later/mobile.patch': patch('two', 'three'),
    'changes/2027-01-01-first/all.patch': patch('one', 'two'),
    'changes/2027-01-01-first/mobile/App/New/B.swift': 'new\n',
  }
  assert.deepEqual(assemble(files), { status: 0, stderr: '', a: 'three\n', b: 'new\n' })
  assert.deepEqual(assemble(files, false), { status: 0, stderr: '', a: 'two\n', b: undefined })
})

test('a change that cannot be used stops the build and is named', windows, () => {
  for (const [file, text, message] of [
    ['2027-01-01-old/mobile.patch', patch('gone', 'x'), /2027-01-01-old\/mobile\.patch does not apply/],
    ['quiet/mobile.patch', patch('one', 'x'), /Name native\/changes\/quiet like/],
    ['2027-01-01-odd/iphone.patch', patch('one', 'x'), /has iphone\.patch\. Use all, mobile or mac/],
    ['2027-01-01-same/mobile/App/A.swift', 'x', /adds App\/A\.swift, which already exists/],
  ] as const) {
    const result = assemble({ ['changes/' + file]: text })
    assert.notEqual(result.status, 0)
    assert.match(result.stderr, message)
  }
})

test('new native files discover existing suites extended across files', windows, () => {
  mkdirSync('release', { recursive: true })
  const root = mkdtempSync(resolve('release/suite-discovery-'))
  try {
    const folder = join(root, 'native/changes/2027-01-01-sample/mobile/Tests/Chat')
    mkdirSync(folder, { recursive: true })
    writeFileSync(join(folder, 'Sample.swift'), [
      '@MainActor @Suite struct NewTests {}',
      '@MainActor',
      'extension ExistingTests {}',
      'nonisolated extension SharedTests {}',
      'struct Helper {}',
      'extension ExistingTests {}',
    ].join('\n'))
    const script = readFileSync('scripts/check-mobile-regressions.sh', 'utf8')
    const start = script.indexOf('change_suites() {')
    const end = script.indexOf('\nrepo=$PWD', start)
    assert.ok(start >= 0 && end > start)
    const result = spawnSync('bash', ['-c', script.slice(start, end) + '\nrepo="$1"\nchange_suites', 'discovery', root], { encoding: 'utf8' })
    assert.equal(result.status, 0, result.stderr)
    assert.deepEqual(result.stdout.trim().split('\n'), ['ExistingTests', 'NewTests', 'SharedTests'])
  } finally {
    rmSync(root, { recursive: true })
  }
})

test('only a build with Bots from the Mac switched on names the Mac when it asks for permission', windows, () => {
  const texts: Record<string, [string, string, string]> = JSON.parse(readFileSync('native/own-bots-permissions.json', 'utf8'))
  const usual: Record<string, [string, string]> = JSON.parse(readFileSync('native/localized-permissions.json', 'utf8'))
  const keys = Object.keys(texts)
  assert.ok(keys.length && keys.every((key) => key in usual))
  mkdirSync('release', { recursive: true })
  for (const choice of ['', '0', '1']) {
    const root = mkdtempSync(resolve('release/own-bots-test-'))
    try {
      for (const folder of ['App/HQMac', 'App/Resources', 'HermesKit', 'Shared']) mkdirSync(join(root, folder), { recursive: true })
      const starts = choice === '0' ? 'true' : 'false'
      writeFileSync(join(root, 'App/HQMac/HQOwnBots.swift'), `static let on = ${starts}\n`)
      writeFileSync(join(root, 'App/Info.plist'), keys.map((key) => `<key>${key}</key><string>Usual</string>\n`).join(''))
      const code = `import sys;from pathlib import Path;sys.path.insert(0,'scripts');import workspace as w;r=Path(sys.argv[1]);w.own_bots(r);w.write_strings(r)`
      const { status, stderr } = spawnSync('python3', ['-B', '-c', code, root], { encoding: 'utf8', env: { ...process.env, HQ_OWN_BOTS: choice } })
      assert.equal(status, 0, stderr)
      const read = (name: string) => readFileSync(join(root, name), 'utf8')
      assert.equal(read('App/HQMac/HQOwnBots.swift'), `static let on = ${choice === '0' ? 'false' : 'true'}\n`)
      for (const key of keys) {
        const said = choice !== '0' ? texts[key] : ['Usual', ...usual[key]]
        assert.ok(read('App/Info.plist').includes(`<key>${key}</key><string>${said[0]}</string>`))
        for (const [index, locale] of ['zh-Hans', 'zh-Hant'].entries())
          assert.ok(read(`App/Resources/${locale}.lproj/InfoPlist.strings`).includes(`"${key}" = "${said[index + 1]}";`))
      }
    } finally {
      rmSync(root, { recursive: true })
    }
  }
})

test('Swift localization handles empty literals, escaped quotes and nested lookups in both scripts', windows, () => {
  const source = String.raw`
    let status = empty ? "" : hqText("Will be removed")
    let title = "He said \"hello\"" + hqText("Connect project")
    let nested = "outer \(join("inner \(hqText("Hide question field"))", hqText("New Chat")))"
    let raw = #"untouched "quote" \#(hqText("Choose a Bot"))"#
    // hqText("This comment is not a lookup")
  `
  const script = String.raw`
import sys, tempfile
from pathlib import Path
sys.path.insert(0, 'scripts')
import localization
source = sys.stdin.read()
lookups = set()
assert 'He said "hello"' in localization.swift_literals(source, lookups)
assert lookups == {'Will be removed', 'Connect project', 'Hide question field', 'New Chat', 'Choose a Bot'}, lookups
with tempfile.TemporaryDirectory() as root:
    root = Path(root)
    (root / 'App/Resources').mkdir(parents=True)
    (root / 'App/Info.plist').write_text('')
    page = root / 'App/Page.swift'
    page.write_text(source)
    localization.write_strings(root)
    for script in ('zh-Hans', 'zh-Hant'):
        table = (root / 'App/Resources' / (script + '.lproj') / 'Localizable.strings').read_text()
        for key in lookups:
            assert f'"{key}" = "' in table, (script, key)
    page.write_text('let label = hqText("Missing sample translation")')
    try:
        localization.write_strings(root)
    except ValueError as error:
        assert 'Missing sample translation' in str(error)
    else:
        raise AssertionError("Missing direct lookup did not stop generation")
`
  const result = spawnSync('python3', ['-B', '-c', script], { input: source, encoding: 'utf8' })
  assert.equal(result.status, 0, result.stderr)
})
