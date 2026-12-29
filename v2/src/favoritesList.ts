import { listFavorites, type ListedFavorites } from './shared/combinedFavorites'
import { get } from './store'

// Main asks this gateway's own window what is on its board, for a window that
// shows All Gateways. Names only; see `listFavorites`.
declare global {
  interface Window { hqFavoritesList?: () => ListedFavorites | undefined }
}
window.hqFavoritesList = () => {
  const { host, prefs, quickNativeGateway } = get()
  return host && listFavorites(prefs.quickBoard, host.gatewayId, quickNativeGateway)
}
