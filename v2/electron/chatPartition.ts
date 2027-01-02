import { randomUUID } from 'node:crypto'
import { linkSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

// A Web Storage quota failure must not hand the default partition to the
// next home. Publish a complete, opaque binding once, without replacing an
// earlier launch's choice. No draft or path is stored in this file.
export function firstChatHome(root: string, gateway: string, scope: string) {
  const file = join(root, 'chat-partition-v1')
  const mine = JSON.stringify([gateway, scope])
  try { return readFileSync(file, 'utf8') === mine } catch (e) {
    if ((e as NodeJS.ErrnoException).code !== 'ENOENT') return false
  }
  const temp = file + '.' + randomUUID()
  try {
    writeFileSync(temp, mine, { flag: 'wx', mode: 0o600 })
    linkSync(temp, file)
  } catch { /* Another launch may have won. Read back the winner below. */ }
  finally { try { unlinkSync(temp) } catch { /* No temporary file. */ } }
  try { return readFileSync(file, 'utf8') === mine } catch (e) {
    // With no file, only a verified Web Storage binding permits import.
    return (e as NodeJS.ErrnoException).code === 'ENOENT' ? undefined : false
  }
}
