import assert from 'node:assert/strict'
import test from 'node:test'
import { formulaValue, SheetError, type Value } from '../src/shared/sheetFormula'
import { contrast, lookColors } from '../src/shared/sheetLook'
import { numberValue } from '../src/shared/workbook'

const grid: Value[][] = [
  ['Region', 'Sales', 'Cost', 'Open'],
  ['North', 120, 80, true],
  ['South', 90, 95, false],
  ['East', undefined, 40, true],
  ['Rye flour', 60, 0, true],
]
const find = (source: string) =>
  formulaValue(source, {
    cell: (sheet, row, column) => {
      if (sheet && sheet !== 'Q1 Sales') throw Error('no sheet')
      return grid[row]?.[column]
    },
    extent: () => ({ rows: grid.length, columns: 4 }),
  })

test('a formula without a saved value is worked out', () => {
  const cases: [string, Value][] = [
    ['SUM(B2:B5)', 270], ['SUM(B:B)-SUM(C2:C5)', 55], ['B2/SUM($B$2:$B$5)', 120 / 270], ['-B2^2', 14400], ['2+3*4%', 2.12],
    ["'Q1 Sales'!B2+1", 121], ['AVERAGE(B2:B5)', 90], ['COUNTA(A2:A5)&" rows"', '4 rows'], ['COUNT(B2:B5)', 3],
    ['IF(B2>C2,"up","down")', 'up'], ['IFERROR(B2/C5,0)', 0], ['IF(FALSE,1/0,"fine")', 'fine'], ['SUMIF(A2:A5,"N*",B2:B5)', 120],
    ['SUMIFS(B2:B5,D2:D5,TRUE,B2:B5,">=60")', 180], ['COUNTIF(B2:B5,"<>90")', 3], ['VLOOKUP("south",A2:C5,3,FALSE)', 95],
    ['INDEX(B2:B5,MATCH("Rye flour",A2:A5,0))', 60], ['XLOOKUP("West",A2:A5,B2:B5,"none")', 'none'], ['ROUND(2.675,2)', 2.68],
    ['ROUNDUP(-1.21,1)', -1.3], ['MOD(-1,3)', 2], ['SUMPRODUCT(B2:B5,C2:C5)', 18150], ['"a""b"', 'a"b'], ['MEDIAN(1,3,2)', 2],
    ['RIGHT("ledger",3)', 'ger'], ['AND(D2,NOT(D3))', true], ['(1+2)*3', 9],
  ]
  for (const [source, wanted] of cases) assert.equal(find(source), wanted, source)
})

test('an error is an error, and a formula beyond this reader is left alone', () => {
  assert.throws(() => find('B2/0'), new SheetError('#DIV/0!'))
  assert.throws(() => find('A2*2'), new SheetError('#VALUE!'))
  for (const source of ['XIRR(B2:B5,C2:C5)', 'Growth*2', 'Other!A1', 'B2:B5', 'SUM(B2'])
    assert.throws(() => find(source), (error) => !(error instanceof SheetError), source)
})

test('IFNA handles only missing values and leaves unknown expressions visible', () => {
  for (const source of ['#N/A', 'NA()', 'MATCH("West",A2:A5,0)'])
    assert.equal(find(`_xlfn.IFNA(${source},99)`), 99, source)
  assert.equal(find('IFNA("#N/A",99)'), '#N/A')
  assert.throws(() => find('_xlfn.IFNA(1/0,99)'), new SheetError('#DIV/0!'))
  assert.throws(() => find('IFNA(#VALUE!,99)'), new SheetError('#VALUE!'))
  assert.equal(find('IFERROR(IFNA(1/0,99),42)'), 42)
  for (const source of ['IFNA(Growth,99)', 'IFERROR(Growth,99)', 'IFNA(#N/AX,99)', 'IFNA(XIRR(B2:B5,C2:C5),99)'])
    assert.throws(() => find(source), (error) => !(error instanceof SheetError), source)
})

test('logical functions skip referenced words and blanks, and PRODUCT needs a number', () => {
  for (const name of ['AND', 'OR']) {
    for (const range of ['B4', 'B4:B4', 'A1:A5'])
      assert.throws(() => find(`${name}(${range})`), new SheetError('#VALUE!'))
    assert.throws(() => find(`${name}("other")`), new SheetError('#VALUE!'))
  }
  assert.equal(find('AND(A2:B4)'), true)
  assert.equal(find('AND(A2,C5)'), false)
  assert.equal(find('OR(A2,C5)'), false)
  assert.equal(find('OR("TRUE",FALSE)'), true)
  assert.equal(find('PRODUCT(B4:B4)'), 0)
  assert.equal(find('PRODUCT(A1:A5,B4,2)'), 2)
  assert.equal(find('PRODUCT(B2:B3)'), 10800)
  assert.equal(find('PRODUCT(C2:C5)'), 0)
})

test('arithmetic errors are caught before comparison or IFERROR and precision is bounded', () => {
  for (const source of ['10^400', 'POWER(10,400)', '(-1)^0.5', 'POWER(-1,0.5)', '1E308*2', '1E308+1E308']) {
    assert.throws(() => find(source), new SheetError('#NUM!'))
    assert.equal(find(`IFERROR(${source},42)`), 42, source)
    assert.equal(find(`IFERROR(${source}>0,42)`), 42, source)
  }
  assert.equal(find('IFERROR(2^3,42)'), 8)
  assert.equal(find('POWER(2,3)'), 8)
  assert.equal(find('IFERROR(ROUND(1,400),0)'), 1)
  assert.equal(find('ROUND(123,-400)'), 0)
  assert.equal(find('ROUND(-2.675,2)'), -2.68)
  assert.equal(find('ROUND(155,-1)'), 160)
  assert.equal(find('ROUNDUP(1.231,400)'), 1.231)
  assert.equal(find('ROUNDDOWN(1.231,2)'), 1.23)
})

test('both separators work in empty arguments, successful branches and error recovery', () => {
  for (const sep of [',', ';']) {
    assert.equal(find(`IFERROR(1/0${sep}"ok")`), 'ok')
    assert.equal(find(`IFNA(#N/A${sep}9)`), 9)
    assert.equal(find(`IFERROR(7${sep}1/0)`), 7)
    assert.equal(find(`IF(FALSE${sep}${sep}7)`), 7)
    assert.equal(find(`IFERROR(1/0${sep})`), undefined)
    assert.equal(find(`IFERROR(1/0+IF(TRUE${sep}"a;b,c"${sep}0)${sep}7)`), 7)
  }
})

test('a loss and a zero show the way the file asks', () => {
  assert.equal(numberValue('-4180', '$#,##0;[Red]($#,##0)', false), '($4,180)')
  assert.equal(numberValue('-4180', '$#,##0;-$#,##0', false), '-$4,180')
  assert.equal(numberValue('0', '_($* #,##0_);_($* (#,##0);_($* "-"_);_(@_)', false), '-')
  assert.equal(numberValue('4180', '$#,##0;[Red]($#,##0)', false), '$4,180')
})

test("a file's colors stay readable on both pages", () => {
  assert.deepEqual(lookColors({}), {})
  // White on dark blue is the same on both.
  assert.deepEqual(lookColors({ fill: '#1f3864', ink: '#ffffff' }), {
    background: 'light-dark(#1f3864, #1f3864)', color: 'light-dark(#ffffff, #ffffff)',
  })
  // A pale fill turns into a quiet shade with light words.
  const pale = lookColors({ fill: '#ddebf7' })
  assert.match(pale.background!, /^light-dark\(#ddebf7, #[2-5]/)
  assert.match(pale.color!, /^light-dark\(#1c1c1c, #f0f0f0\)$/)
  // Yellow words on a white page are darkened.
  assert.doesNotMatch(lookColors({ ink: '#ffff00' }).color!, /light-dark\(#ffff00/)
})

test('dark stripes are subtle, highlighted cells stay distinct and their text stays bright', () => {
  const dark = (pair: string) => {
    const hex = pair.match(/, #([0-9a-f]{6})\)$/)![1]
    return [0, 2, 4].map((i) => parseInt(hex.slice(i, i + 2), 16)) as [number, number, number]
  }
  const stripe = lookColors({ fill: '#f3f7fb', ink: '#233c52' })
  const highlight = lookColors({ fill: '#d9f2e5', ink: '#176643' })
  const band = dark(stripe.background!)
  assert.ok(contrast(band, [32, 32, 32]) < 1.4)
  const [red, green, blue] = dark(highlight.background!)
  assert.ok(green - Math.max(red, blue) > 10)
  for (const style of [stripe, highlight]) {
    assert.ok(contrast(dark(style.color!), dark(style.background!)) >= 9)
  }
})
