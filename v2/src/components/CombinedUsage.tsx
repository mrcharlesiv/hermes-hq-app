import { Fragment } from 'react'
import { RefreshCw } from 'lucide-react'
import { useHQ } from '../store'
import { AccountOffer } from './AccountOffer'
import { uiText } from '../shared/localization'
import { useCombinedUsage, usageGatewayStatus } from './useCombinedUsage'
import { ProviderDetails } from './UsageMeter'
import { Button, Row, Section } from './ui'

/** Allowances only. Token counts and billing remain with the selected Bot. */
export function CombinedUsageAllowances() {
  const { gateways, loading, reload } = useCombinedUsage()
  // Another account can only be added here for the window's own gateway.
  const own = useHQ(s => s.gatewayTabs?.id ?? '')
  return <div className="combined-usage">
    {gateways.map((gateway, index) => <Section key={gateway.key} title={<span role="heading" aria-level={3}>{gateway.name}</span>}
      action={index === 0 ? <Button plain icon={RefreshCw} label={uiText('Refresh usage')} busy={loading} onClick={reload} /> : undefined}>
      {gateway.groups.map((group, i) => <Fragment key={i}>
        <ProviderDetails group={group} mode="single" now={Date.now()} />
        {gateway.id === own && <AccountOffer groups={gateway.groups} index={i} profile={gateway.profile} />}
      </Fragment>)}
      {!gateway.groups.length && <Row>{uiText(usageGatewayStatus[gateway.state])}</Row>}
    </Section>)}
  </div>
}
