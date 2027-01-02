import { useState, type ReactNode } from 'react'
import { ChevronLeft, Gauge } from 'lucide-react'
import { uiText } from '../../shared/localization'
import { errorWords } from '../../shared/errorWords'
import { get, loadRoster, useHQ } from '../../store'
import { clawAbout, clawPin } from '../../shared/clawAbout'
import type { ClawSection } from '../../shared/clawSections'
import { pinIcon } from '../NavigationIcon'
import { Row, Section } from '../ui'

/** The gateway advertises its methods at sign-in. Rereading the same page
 * without a new connection cannot reveal newly granted access. */
export function ClawUnavailable({ title, refresh }: { title: string; refresh?: () => void }) {
  const [checking, check] = useState(false)
  const [checked, done] = useState(false)
  const offline = useHQ((s) => s.status === 'offline' && s.error)
  const reconnect = async () => {
    check(true)
    try {
      await loadRoster('retry')
      if (get().status === 'online') {
        done(true)
        refresh?.()
      }
    } finally {
      check(false)
    }
  }
  return (
    <Section>
      <Row>
        <strong>{title}</strong>
        <span className="claw-access-note" role="status">
          {checking ? uiText('Reconnecting…') : offline ? errorWords(offline) : checked
            ? uiText('Still unavailable. Check your access with the gateway administrator.')
            : uiText('Check your access with the gateway administrator, then reconnect to refresh available features.')}
        </span>
        <button className="secondary" type="button" disabled={checking} onClick={reconnect}>
          {uiText('Reconnect to refresh')}
        </button>
      </Row>
    </Section>
  )
}

export function ClawNoMatches({ clear }: { clear: () => void }) {
  return (
    <div className="claw-empty">
      <strong role="status">{uiText('No matching records')}</strong>
      <button className="secondary" type="button" onClick={clear}>{uiText('Clear filter')}</button>
    </div>
  )
}

/** The top of every OpenClaw page: what it is for, or the way back from a detail. */
export function ClawHead({
  section,
  status,
  back,
  picker,
  children,
}: {
  section: ClawSection
  status?: ReactNode
  back?: { label: string; title: string; disabled: boolean; action: () => void }
  picker?: ReactNode
  children?: ReactNode
}) {
  const Icon = pinIcon(clawPin(section), Gauge)
  return (
    <div className={'claw-head' + (back ? ' claw-navigation' : '')}>
      {back ? (
        <button className="secondary" disabled={back.disabled} onClick={back.action}>
          <ChevronLeft size={14} />
          {back.label}
        </button>
      ) : (
        <Icon className="setting-mark" size={32} aria-hidden="true" />
      )}
      <div className="claw-about">
        {back ? <h3>{back.title}</h3> : <p>{uiText(clawAbout[section])}</p>}
        {status && <small>{status}</small>}
      </div>
      <div className="claw-tools">
        {picker}
        {children}
      </div>
    </div>
  )
}
