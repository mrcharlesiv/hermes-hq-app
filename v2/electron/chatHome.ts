import { createHash, randomUUID } from 'node:crypto'
import { existsSync, linkSync, mkdirSync, readFileSync, realpathSync, renameSync, unlinkSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'

const name = 'chat-home.json'
const real = (path: string) => {
  try {
    return realpathSync(path)
  } catch {
    return resolve(path)
  }
}

// Every Hermes folder on this computer shares one data folder and one page storage. The first folder keeps
// the files and drafts already there. Another one gets a name to keep its own beside them.
export function chatHome(root: string, folder: string) {
  const home = real(folder)
  const file = join(root, name)
  const saved = () => {
    try {
      const value = JSON.parse(readFileSync(file, 'utf8'))?.home
      return typeof value === 'string' && value ? real(value) : undefined
    } catch {
      return
    }
  }
  const first = saved()
  if (first === home) return ''
  const temp = file + '.' + randomUUID()
  try {
    // A folder that was moved or removed cannot claim its drafts again, so the one in use takes them over.
    if (existsSync(home) && (!first || !existsSync(first))) {
      mkdirSync(root, { recursive: true, mode: 0o700 })
      writeFileSync(temp, JSON.stringify({ home }), { flag: 'wx', mode: 0o600 })
      if (first) renameSync(temp, file)
      else linkSync(temp, file)
    }
  } catch {
    // Read back below. With nothing readable, the drafts stay where they were.
  } finally {
    try {
      unlinkSync(temp)
    } catch {
      // Renamed, or never written.
    }
  }
  const owner = saved()
  return !owner || owner === home ? '' : createHash('sha256').update(home).digest('hex').slice(0, 16)
}
