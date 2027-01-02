/** Standalone HQ messaging. A saved secret never travels back to a client. */
export const channelNames = { slack: 'Slack', telegram: 'Telegram', discord: 'Discord', whatsapp: 'WhatsApp' } as const
export type Channel = keyof typeof channelNames
export type ChannelStatus = {
  revision: string
  bots: { id: string; name: string; eligible: boolean }[]
  routes: {
    provider: Channel
    agentId: string
    senders: string[]
    room: string
    state: 'starting' | 'listening' | 'retrying' | 'paused'
    failed: boolean
  }[]
}
type Change = { agentId: string; revision: string; confirm: true }
export type ChannelChange = Change & (
  | { action: 'remove'; provider: Channel }
  | { action: 'install'; provider: 'slack'; clientId: string; redirect: string; room: string; senders: string }
  | { action: 'enable'; provider: Channel; senders: string; room: string; token?: string; appToken?: string
      callback?: string; clientSecret?: string; phoneId?: string; appSecret?: string; verifyToken?: string }
)
export type ChannelReply = ChannelStatus & { url?: string }
/** A Slack sign-in that did not finish. Without `signInValid` the person signs in again. */
export type ChannelProblem = { message: string; signInValid: boolean }

/** What one setup page holds until it is enabled. Nothing here is saved or shared with another Bot. */
export type ChannelDraft = { fields: Record<string, string>; oauth: boolean; started: boolean }
export const emptyChannelDraft: ChannelDraft = { fields: {}, oauth: false, started: false }
export const channelDraftChanged = ({ fields, started }: ChannelDraft) => started || Object.values(fields).some(Boolean)

/** Only what the chosen way to sign in uses. The other way's fields stay on the page. */
export function channelEnableFields({ fields, oauth }: ChannelDraft, provider: Channel) {
  const { token, callback, clientSecret, appToken, phoneId, appSecret, verifyToken } = fields
  return {
    senders: fields.senders?.trim() ?? '', room: fields.room?.trim() ?? '',
    ...(provider === 'slack' ? { appToken } : {}),
    ...(provider === 'whatsapp' ? { phoneId, appSecret, verifyToken } : {}),
    ...(provider === 'slack' && oauth ? { callback, clientSecret } : { token }),
  }
}
/** Keep everything to correct a sign-in that still works. Otherwise drop its one-use URL and secret, and nothing else. */
export function afterFailedEnable(draft: ChannelDraft, signInValid: boolean): ChannelDraft {
  if (!draft.oauth || signInValid) return draft
  const { callback: _callback, clientSecret: _secret, ...fields } = draft.fields
  return { ...draft, fields, started: false }
}
