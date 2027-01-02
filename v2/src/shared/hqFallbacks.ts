/** The stamp identifies this exact model, account and endpoint. No credential goes back to a client. */
export type FallbackChoice = { id: string; stamp: string }
export type FallbackModel = FallbackChoice & { recipient: string; local: boolean }
export type FallbackSettings = {
  botName: string
  revision: string
  primary: string
  supported: boolean
  localOnly: boolean
  proactive: boolean
  requireLocal: boolean
  order: string[]
  stale: boolean
  models: FallbackModel[]
}
export type FallbackChange = { revision: string; localOnly: boolean; proactive?: boolean; choices: FallbackChoice[] }
export const maxFallbacks = 3
export const fallbackReview = 'For chats and schedules using the Bot’s default, each listed account may receive messages, history, instructions, notes, files and connected app data. Servers may forward data. Charges and spending limits apply.'
export const fallbackHelp = 'HQ tries these models in order if the default is rate limited or unavailable before a reply starts.'
export const proactiveLabel = 'Skip rate-limited models'
export const proactiveHelp = 'HQ skips models that report no requests or tokens left until their stated reset time. Your next message may go straight to a fallback account.'
export const fallbackChanged = 'The Bot, account or fallback models changed. Reload and review them again.'
