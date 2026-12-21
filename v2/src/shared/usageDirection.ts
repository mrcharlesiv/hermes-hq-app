// Provider allowances only. Context/token fullness always shows used.
export const usageDirectionKey = 'hqn.usageBars'
export type UsageDirection = 'left' | 'used'
export const usageDirection = (value: unknown): UsageDirection => value === 'used' ? 'used' : 'left'
export const usageTitle = (direction: UsageDirection) => direction === 'used' ? 'Usage used' : 'Usage remaining'
export const usageSortTitle = (direction: UsageDirection) => direction === 'used' ? 'Most used first' : 'Lowest first'

export function allowanceReading(left: number | null | undefined, direction: UsageDirection, precision: number) {
  if (left == null || !Number.isFinite(left)) return undefined
  const remaining = Math.max(0, Math.min(100, left))
  const fill = direction === 'used' ? 100 - remaining : remaining
  // Round the reported remainder once, then complement: both directions agree.
  const scale = 10 ** precision
  const roundedLeft = Math.round(remaining * scale) / scale
  const figure = direction === 'used' ? 100 - roundedLeft : roundedLeft
  let percent = figure.toFixed(precision) + '%'
  if (fill > 0 && figure === 0) percent = precision ? '<' + (1 / scale).toFixed(precision) + '%' : '<1%'
  if (fill < 100 && figure === 100) percent = precision ? '>' + (100 - 1 / scale).toFixed(precision) + '%' : '>99%'
  return { fill, percent, text: percent + ' ' + direction }
}
