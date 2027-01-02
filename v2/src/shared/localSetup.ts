import { onThisComputer } from './computer'

/** Why a page that works on this computer's own Hermes cannot open. Trying again alone does not fix these. */
export type SetupCause = 'install' | 'profile' | 'mismatch'
export const setupMessages: Record<SetupCause, string> = {
  install: 'Hermes Agent’s source installation wasn’t found on this Mac.',
  profile: 'This Bot’s Hermes profile wasn’t found on this Mac.',
  mismatch: 'The gateway and this Mac use different folders for this Bot’s Hermes profile.',
}
/** Errors cross to the window as text, so the cause is read back from HQ's own sentence. */
export function setupCause(error?: string) {
  return (Object.keys(setupMessages) as SetupCause[]).find(
    (cause) => error === setupMessages[cause] || error === onThisComputer(setupMessages[cause]),
  )
}
