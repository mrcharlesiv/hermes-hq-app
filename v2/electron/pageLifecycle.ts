import type { BrowserWindow, MessageBoxOptions } from 'electron'
import { say } from './dialogText'
import type { DeviceLink } from './userDevice/service'

type PageWindow = Pick<BrowserWindow, 'on'> & { webContents: Pick<BrowserWindow['webContents'], 'on'> }

/**
 * A window outlives its page: the first load, a reload and a crash all end what the page was doing.
 * Closing this Mac's link to the gateway is permanent, so only the end of the window may do it.
 */
export function followPage(w: PageWindow, device: Pick<DeviceLink, 'stopRunning' | 'close'> | undefined, on: {
  navigating: () => void
  /** The page is gone. The window may load another. */
  leave: () => void
  closed: () => void
}) {
  const leave = () => {
    device?.stopRunning()
    on.leave()
  }
  w.webContents.on('did-start-navigation', (event) => {
    if (!event.isMainFrame) return
    on.navigating()
    leave()
  })
  w.webContents.on('render-process-gone', leave)
  w.on('closed', () => {
    device?.close()
    on.closed()
  })
}

/** Register after followPage so page-owned work is closed before a fresh page starts.
 * Keep the window and its gateway. Recovery never retries a send or an assignment. */
export function recoverPage(w: BrowserWindow, on: {
  stopping: () => boolean
  ask: (options: MessageBoxOptions) => Promise<{ response: number }>
  notify: (detail: string) => void
}) {
  const web = w.webContents
  const stopped = () => w.isDestroyed() || web.isDestroyed() || on.stopping()
  const detail = () => say('Live tools in this window stopped. Bots may still be working. Check the chat before retrying.')
  let last = -Infinity
  let asking = false
  let recovering = false
  const reload = () => {
    recovering = true
    web.reload()
  }
  web.on('did-finish-load', () => {
    if (!recovering || stopped()) return
    recovering = false
    last = Date.now()
    on.notify(say('Window crashed') + ' · ' + detail())
  })
  web.on('render-process-gone', (_event, { reason }) => {
    if (reason === 'clean-exit' || stopped() || asking) return
    const now = Date.now()
    const again = recovering || now - last < 10_000
    last = now
    if (!again) return reload()
    recovering = false
    asking = true
    void on.ask({
      type: 'warning',
      message: say('Window crashed'),
      detail: detail(),
      buttons: [say('Close Window'), say('Try Again')],
      defaultId: 1,
      cancelId: 0,
      noLink: true,
    }).catch(() => ({ response: 0 })).then(({ response }) => {
      asking = false
      if (stopped() || !web.isCrashed()) return
      if (response === 1) reload()
      else w.close()
    })
  })
}
