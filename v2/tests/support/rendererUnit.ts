import { transformSync } from 'esbuild'
import { readFileSync } from 'node:fs'

// Run a renderer module with a test window and explicit imports, without
// loading the application store or reading local settings in Node.
export function rendererUnit<T>(file: string, imports: Record<string,unknown>, window: EventTarget) {
  const {code} = transformSync(readFileSync(file, 'utf8'), {loader:'ts',format:'cjs'})
  const module = {exports:{} as T}
  new Function('module','require','window',code)(module, (id:string) => {
    if (!(id in imports)) throw Error('Missing test dependency: '+id)
    return imports[id]
  }, window)
  return module.exports
}
