import { canUseMicrophone } from './availability'
import { wordsMode } from './liveWords'
import type { HostInfo } from './types'

export type SpeechChoice = 'off' | 'mac' | 'gateway'
export type SourceSpeech = { choice: SpeechChoice; revision: string }

// A projection, not a preference transfer. In particular this carries no
// fallback permission, language, toolbar choices, provider settings or keys.
export function speechChoice(host: HostInfo | undefined, prefs: Parameters<typeof wordsMode>[0]): SpeechChoice {
  if (!canUseMicrophone(host, prefs)) return 'off'
  if (wordsMode(prefs, host?.platform === 'darwin') === 'mac') return 'mac'
  return prefs.gatewayTranscription === true ? 'gateway' : 'off'
}

export type LinkedDictation = {
  token: string
  scope?: string
  owner?: import('./linkedBots').ConversationOwner
  revision: string
  words: import('./liveWords').WordsInput
}
export type SourceSpeechOps = {
  sourceSpeech: [{ choice: SpeechChoice }, void]
  linkedDictation: [LinkedDictation, import('./liveWords').WordsOps['liveWords'][1]]
}
