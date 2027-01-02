import { installGuide } from '../shared/connectHelp'
import { errorWords } from '../shared/errorWords'
import { uiText } from '../shared/localization'
import { setupCause } from '../shared/localSetup'
import { fill } from '../shared/modelFallback'
import type { Bot } from '../shared/types'
import { toast, useHQ } from '../store'
import { Feedback, Select } from './ui'

/** Feedback for a page that needs this computer's Hermes. Anything but a setup problem keeps the plain retry. */
export function SetupFeedback({
  loading,
  error,
  reload,
  bot,
  local,
  choose,
}: {
  loading: boolean
  error?: string
  reload: () => void
  bot: Bot
  local?: boolean
  /** Opens the same page for another Bot. Leave it out where every Bot shares one profile. */
  choose?: (id: string) => void
}) {
  const bots = useHQ((s) => (local ? s.localBots : s.bots))
  const cause = loading ? undefined : setupCause(error)
  if (!cause) return <Feedback loading={loading} error={error} reload={reload} />
  const others = bots.filter((b) => !b.members && b.id !== bot.id)
  return (
    <div className="setup-feedback" role="alert" data-cause={cause}>
      <strong>{fill('%@ needs setup', bot.name)}</strong>
      <p>{errorWords(error)}</p>
      <div>
        <button
          className="secondary"
          onClick={() => void window.hq.call('external', { url: installGuide }).catch(toast)}
        >
          {uiText('Setup Guide')}
        </button>
        {cause !== 'install' && choose && others.length > 0 && (
          <Select
            label={uiText('Choose another Bot')}
            value=""
            options={[['', uiText('Choose another Bot')], ...others.map((b): [string, string] => [b.id, b.name])]}
            change={(id) => id && choose(id)}
          />
        )}
        <button className="secondary" onClick={reload}>
          {uiText('Check again')}
        </button>
      </div>
    </div>
  )
}
