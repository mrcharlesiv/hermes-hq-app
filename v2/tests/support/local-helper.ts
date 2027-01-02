import type { ElectronApplication } from '@playwright/test'

/** Makes local helper reads fail, or answers them, and records the links that would open. */
export async function localHelper(app: ElectronApplication, results: Record<string, { error: string } | { value: unknown }>) {
  await app.evaluate(({ ipcMain }, results) => {
    type Call = (event: unknown, name: string, input: any) => unknown
    const shared = globalThis as any
    shared.results = results
    shared.links ??= []
    if (shared.wrapped) return
    shared.wrapped = true
    const handlers = (ipcMain as unknown as { _invokeHandlers: Map<string, Call> })._invokeHandlers
    const real = handlers.get('hq:call')!
    handlers.set('hq:call', (event, name, input) => {
      if (name === 'external') return void shared.links.push(input.url)
      const found = shared.results[name]
      if (!found) return real(event, name, input)
      if ('error' in found) throw Error(found.error)
      return found.value
    })
  }, results)
}
