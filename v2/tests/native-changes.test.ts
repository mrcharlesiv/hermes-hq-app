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
