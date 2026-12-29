import { ArrowUpToLine, FolderOpen, GitBranch, MoreHorizontal, SquarePen, Volume2 } from 'lucide-react'
import { uiText } from '../shared/localization'
import { navigationIcons } from './NavigationIcon'
import { menuGroups, type Action } from './ui'

type Run = () => void
export type ChatActionSpec = {
  share?: Run
  find: Run
  info?: Action
  details?: Action[]
  first?: { action: Run; disabled?: boolean }
  extra?: Action[]
  create?: Run
  branch?: Run
  rename?: Action
  threads?: Action[]
  readReplies?: { checked: boolean; action: Run }
  files?: Action[]
  viewing?: Action[]
  status?: Action[]
  botActions?: Action[]
}

/** Presentation only. Callers supply owner-bound commands, never a profile to resolve here. */
export function chatActionMenu(spec: ChatActionSpec) {
  const quick: Action[] = [
    ...(spec.share ? [{ label: uiText('Share'), icon: navigationIcons.share, action: spec.share }] : []),
    { label: uiText('Find in chat'), icon: navigationIcons.search, hint: '⌘ F', action: spec.find },
    ...(spec.info ? [spec.info] : []),
  ]
  const quickActions = quick.length === 3 ? quick as [Action, Action, Action] : undefined
  return {
    quickActions,
    items: menuGroups([
      ...(!quickActions ? quick : []),
      ...(spec.details ?? []),
      ...(spec.first ? [{ label: uiText('Go to first message'), icon: ArrowUpToLine, hint: '⌘ Home', ...spec.first }] : []),
      ...(spec.extra ?? []),
      ...(spec.create ? [{ label: uiText('New chat'), icon: SquarePen, hint: '⌥ ⌘ N', action: spec.create }] : []),
      ...(spec.branch ? [{ label: uiText('Branch chat'), icon: GitBranch, action: spec.branch }] : []),
      ...(spec.rename ? [spec.rename] : []),
      ...(spec.threads ?? []),
      ...(spec.readReplies ? [{ label: uiText('Read Replies Aloud'), icon: Volume2, choice: 'checkbox' as const, ...spec.readReplies }] : []),
      ...(spec.files?.length ? [{ label: uiText('Files'), icon: FolderOpen, sub: spec.files }] : []),
    ], spec.viewing ?? [], spec.status ?? [], spec.botActions?.length
      ? [{ label: uiText('Bot actions'), icon: MoreHorizontal, sub: spec.botActions }] : []),
  }
}
