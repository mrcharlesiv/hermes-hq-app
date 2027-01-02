import type { ReactNode } from 'react'
import { uiText } from '../shared/localization'
import { Dialog } from './ui'

/** Asked before unsaved work on `name` is lost. Escape and the first focus both keep editing. */
export function DiscardChanges({ name, children, keep, discard }: {
  name: string; children: ReactNode; keep(): void; discard(): void
}) {
  return <Dialog header label={uiText('Discard changes to %@?').replace('%@', () => name)} onClose={keep} footer={<>
    <button className="secondary" data-focus onClick={keep}>{uiText('Keep editing')}</button>
    <button className="primary" onClick={discard}>{uiText('Discard changes')}</button>
  </>}>
    <div className="dialog-body">{children}</div>
  </Dialog>
}
