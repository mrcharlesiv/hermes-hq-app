import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { approval, checkPR, reviewPR } from './check-pr.mjs'

const template = readFileSync(new URL('./pull_request_template.md', import.meta.url), 'utf8').replaceAll(
  '\r',
  '',
)
const review = template
  .replace(/<!--[\s\S]*?-->/g, '')
  .replace('## Change', '## Change\nMake the theme follow system appearance.')
  .replace('## Simplicity', '## Simplicity\nReuse the existing Theme picker.')
  .replace('## Design evidence', '## Design evidence\nCompare the same fictional chat in both themes.')
  .replace('## Verification', '## Verification\nAppearance passed on all three devices.')
  .replace('## Release note', '## Release note\nv2/release-notes/next/theme.json')
  .replaceAll('- [ ]', '- [x]')
  .replaceAll(/^- \[x\] (?:Small|New|Internal)/gm, (line) => line.replace('[x]', '[ ]'))
  .replace('\n- Desktop |\n', '\n- Desktop | settings | Settings → Appearance\n')
  .replace('\n- iPhone |\n', '\n- iPhone | settings | More → Settings → Appearance\n')
  .replace('\n- iPad |\n', '\n- iPad | settings | More → Settings → Appearance\n')

function desktop(route) {
  return review.replace('settings | Settings → Appearance', route)
}

test('the route examples in CONTRIBUTING pass in the real template', () => {
  const guide = readFileSync(new URL('../CONTRIBUTING.md', import.meta.url), 'utf8').replaceAll('\r', '')
  const examples = [...guide.matchAll(/```md\n(- Desktop \| [\s\S]*?)\n```/g)]
  assert.ok(examples.length >= 2)
  for (const [, routes] of examples) {
    const body = review.replace(
      /## Navigation[\s\S]*?## Simplicity/,
      '## Navigation\n' + routes + '\n\n## Simplicity',
    )
    assert.deepEqual(checkPR(body), [])
  }
})

test('a filled template passes, instructions and unchecked boxes do not count', () => {
  assert.deepEqual(checkPR(review.replaceAll('\n', '\r\n')), [])
  assert.ok(checkPR(null).length)
  assert.ok(checkPR(template).length)
  // Three reviews, the kind and privacy.
  assert.equal(checkPR(review.replaceAll('- [x]', '- [ ]')).length, 5)
  for (const title of [
    'Change',
    'Kind',
    'Navigation',
    'Simplicity',
    'Design evidence',
    'Verification',
    'Release note',
    'Privacy',
  ]) {
    assert.ok(checkPR(review.replace('## ' + title, '## Missing')).length, title)
  }
  assert.ok(checkPR(review.replace('Appearance passed on all three devices.', '')).length)
  assert.ok(
    checkPR(review.replace('Compare the same fictional chat in both themes.', '<!-- example -->')).length,
  )
  assert.ok(checkPR(review + '\n## Navigation\nNo UI change — Internal only.').length)
})

const form =
  '\n## Kind\n- [x] Internal: tests, docs or tooling\n## Release note\nNone — Only checks changed.\n## Privacy\n' +
  review.split('## Privacy\n')[1].trim()

test('internal changes need a reason and results, with evidence for UI files', () => {
  const internal =
    '## Change\nFix CI\n## Navigation\nNo UI change — Runs in Actions only.\n## Verification\nTested locally.' +
    form
  assert.deepEqual(checkPR(internal, ['.github/workflows/checks.yml', 'v2/DESIGN.md']), [])
  assert.ok(checkPR(internal.replace('Runs in Actions only.', 'TBD')).length)
  assert.ok(checkPR(internal.replace('Tested locally.', '')).length)
  for (const file of [
    'src/components/Message.tsx',
    'src/icons/places.ts',
    'src/base.css',
    'src/rail.ts',
    'src/shared/rail.ts',
    'src/shared/macTheme.ts',
    'src/shared/macPalettes.json',
    'native/PhoneDock.swift',
    'native/ios-more.patch',
    'tests/design.spec.ts-snapshots/example.png',
  ]) {
    assert.match(checkPR(internal, ['v2/' + file]).join(' '), /Design evidence/, file)
    assert.deepEqual(
      checkPR(internal + '\n## Design evidence\nThe same fixture rendered identically.', ['v2/' + file]),
      [],
    )
  }
})

test('configuration must have the right parent and fit the device budget', () => {
  for (const [from, to] of [
    ['Settings → Appearance', 'More → Settings → Appearance'],
    ['Settings → Appearance', 'Settings → Settings navigation → Appearance'],
    ['More → Settings → Appearance', 'More → App → Appearance'],
    ['More → Settings → Appearance', 'More → Settings → Display → Appearance'],
    ['More → Settings → Appearance', 'More → Settings → '],
    ['- iPhone | settings | More → Settings → Appearance', ''],
    [
      '- iPhone | settings | More → Settings → Appearance',
      '- iPhone | detail | Settings → Appearance → App Icon',
    ],
  ])
    assert.ok(checkPR(review.replace(from, to)).length, to)
})

test('route counts distinguish compact Settings, contextual actions and zero navigation', () => {
  assert.deepEqual(reviewPR(review).counts, [
    { device: 'Desktop', kind: 'settings', count: 2, compact: 3 },
    { device: 'iPhone', kind: 'settings', count: 3, compact: undefined },
    { device: 'iPad', kind: 'settings', count: 3, compact: undefined },
  ])
  const examples = [
    ['index | More', 1],
    ['index | Settings', 1, 2],
    ['work | More -> Tasks', 2],
    ['detail | More → Tasks → Due date', 3],
    ['detail | Settings → Appearance → App look', 3, 4],
    ['action | Inspector', 1],
    ['action | Settings → Add gateway', 2],
    ['action | Settings → Studio Switch', 2],
    ['action | + → Model', 2],
    ['in place | Chat composer', 0],
  ]
  for (const [route, count, compact] of examples) {
    const result = reviewPR(desktop(route))
    assert.deepEqual(result.errors, [], route)
    assert.equal(result.counts[0].count, count)
    assert.equal(result.counts[0].compact, compact)
  }
})

test('a pin also needs the same destination on the same platform by its ordinary route', () => {
  for (const [label, path] of [
    ['Jobs', 'work | More → Jobs'],
    ['Device Access', 'settings | Settings → Device Access'],
    ['Composio', 'detail | More → Connect Apps → Composio'],
  ]) {
    const result = reviewPR(desktop('pin | ' + label + '\n- Desktop | ' + path))
    assert.deepEqual(result.errors, [])
    assert.equal(result.counts[0].count, 1)
  }
  for (const route of [
    'pin | Appearance',
    'pin | More → Jobs\n- Desktop | work | More → Jobs',
    'pin | Jobs\n- Desktop | work | More → Tasks',
    'pin | Jobs\n- Desktop | in place | Jobs',
    'pin | Jobs\n- iPhone | work | More → Jobs',
  ])
    assert.ok(checkPR(desktop(route)).length, route)
})

test('distinguish a legitimate nested detail from a page, search or bypass', () => {
  assert.deepEqual(
    checkPR(review.replace('settings | More → Settings → Appearance', 'index | More → Settings')),
    [],
  )
  const icon = review.replace(
    'settings | More → Settings → Appearance',
    'detail | More → Settings → Appearance → App Icon',
  )
  assert.deepEqual(checkPR(icon), [])
  assert.equal(reviewPR(icon).counts[1].count, 4)
  assert.ok(checkPR(icon.replace(' → App Icon', '')).length)
  for (const route of [
    'index | More → Jobs',
    'index | More → Settings',
    'work | Settings → Tasks',
    'work | More → Tools → Jobs',
    'detail | More → Due date',
    'detail | Menu → More → Tasks',
    'detail | More → Settings → Appearance → App look',
    'detail | Search → Appearance',
    'action | Chat → Menu → Inspector',
    'action | More → Tasks',
    'action | Settings → Appearance',
    'settings | Settings → Add gateway',
    'in place | More → Jobs',
    'in place | More -> Jobs',
    'unknown | Jobs',
    'unavailable | N/A',
  ])
    assert.ok(checkPR(desktop(route)).length, route)
})

test('a limitation is allowed but at least one supported platform is required', () => {
  assert.deepEqual(checkPR(desktop('unavailable | iOS system share sheet only')), [])
  assert.ok(checkPR(review.replaceAll(/settings \| .*$/gm, 'unavailable | Unsupported device')).length)
})

test('one kind is ticked, and a new feature names its approved issue', async () => {
  const feature = review
    .replace('- [x] Bug fix', '- [ ] Bug fix')
    .replace('- [ ] New feature', '- [x] New feature')
  assert.match(checkPR(feature).join(' '), /Name the approved issue/)
  const named = feature.replace('approved in #', 'approved in #12')
  assert.deepEqual(checkPR(named), [])
  assert.equal(reviewPR(named).form.issue, 12)
  assert.equal(reviewPR(review).form.issue, undefined)
  assert.match(checkPR(review.replace('- [ ] Small', '- [x] Small')).join(' '), /Tick one line/)
  assert.match(checkPR(review.replace('- [x] Bug fix', '- [x] Something else')).join(' '), /Tick one line/)
  const labelled =
    (...names) =>
    async () => ({ labels: names.map((name) => ({ name })) })
  assert.equal(await approval(12, labelled('idea', 'approved')), undefined)
  assert.match(await approval(12, labelled('idea')), /not approved yet/)
  assert.match(await approval(12, async () => undefined), /not an issue/)
  assert.match(
    await approval(12, async () => ({ pull_request: {}, labels: [{ name: 'approved' }] })),
    /not an issue/,
  )
})

test('a change people see brings its release note', () => {
  const code = 'v2/electron/main.ts'
  assert.match(checkPR(review, [code]).join(' '), /Add your release note as a file/)
  assert.deepEqual(checkPR(review, [code, 'v2/release-notes/next/theme.json']), [])
  assert.ok(checkPR(review, [code, 'v2/release-notes/next/README.md']).length)
  const none = review.replace('v2/release-notes/next/theme.json', 'None — Nobody can see it.')
  assert.deepEqual(checkPR(none, [code]), [])
  assert.ok(checkPR(none.replace('Nobody can see it.', ''), [code]).length)
  assert.deepEqual(checkPR(review, ['v2/native/AGENTS.md']), [])
})

test('only HQ 2 takes changes', () => {
  for (const file of ['App/AppModel.swift', 'windows/src/App.xaml', 'ShareKit/A.swift', 'project.yml'])
    assert.match(checkPR(review, [file, 'v2/src/store.ts']).join(' '), /Only HQ 2, in v2\/, takes changes/, file)
  // The same names inside HQ 2 are fine.
  assert.deepEqual(checkPR(review, ['v2/packaging/windows/a.json', 'v2/native/App/README.md']), [])
})

test('guides and checks outside v2 need no HQ 2 routes', () => {
  const body =
    '## Change\nExplain the form\n## Verification\nRead it through.' + form.replace(/None.*/, 'None — Only the guide.')
  assert.deepEqual(checkPR(body, ['CONTRIBUTING.md']), [])
  assert.ok(checkPR(body, ['CONTRIBUTING.md', 'v2/src/store.ts']).length)
})
