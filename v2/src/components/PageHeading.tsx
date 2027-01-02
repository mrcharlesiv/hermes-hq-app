import { thisComputer, macOrWindows } from '../shared/computer'
import type { Ref, ReactNode } from 'react'
import { ChevronDown } from 'lucide-react'
import { openGateways } from '../native'
import { useHQ } from '../store'
import { GatewaySwitcher } from './GatewaySwitcher'

export function PageTitle({ title, ref, picker }: {
  title: string
  ref?: Ref<HTMLHeadingElement>
  picker?: Ref<HTMLSpanElement>
}) {
  const heading = <h2 ref={ref} tabIndex={ref ? -1 : undefined}>{title}</h2>
  return picker ? <div className="claw-title">{heading}<span ref={picker} /></div> : heading
}

export function PageHeading({
  title,
  ref,
  picker,
  onOpen,
  scope,
  source,
}: {
  title: string
  ref?: Ref<HTMLHeadingElement>
  picker?: Ref<HTMLSpanElement>
  onOpen?: () => HTMLElement | null
  scope?: string
  source?: ReactNode
}) {
  const gateway = useHQ((s) => s.host?.gatewayName || thisComputer(s.host?.platform))
  const canSwitch = useHQ((s) => s.host?.canSwitchGateways)
  const switches = useHQ((s) => macOrWindows(s.host?.platform))
  const name = (
    <span className="ellipsis" title={gateway}>
      {gateway}
    </span>
  )
  const label = 'Gateways, ' + gateway
  const choice = (
    <>
      {name}
      <ChevronDown size={12} aria-hidden="true" />
    </>
  )
  return (
    <div className="page-heading">
      <PageTitle title={title} ref={ref} picker={picker} />
      {source ?? (!canSwitch ? (
        name
      ) : switches && !window.hq.utility ? (
        <GatewaySwitcher label={label} onOpen={onOpen}>
          {choice}
        </GatewaySwitcher>
      ) : (
        <button
          type="button"
          aria-label={label}
          aria-haspopup="dialog"
          onClick={() => {
            onOpen?.()
            openGateways()
          }}
        >
          {choice}
        </button>
      ))}
      {scope && <small className="page-scope">· {scope}</small>}
    </div>
  )
}
