import { gatewayScope } from './sessionReads'
import { hasProjects, isHQ } from './shared/availability'
import { canStartChat } from './shared/chatStarters'
import { uiText } from './shared/localization'
import { folderDraft, folderFor } from './shared/newChatChoices'
import { projectKey } from './shared/projectChats'
import { stringList } from './shared/sync'
import type { ChatProject } from './shared/types'
import {
  changeSessionDraft,
  get,
  guardBotInfo,
  guardWorkspace,
  newDraftKey,
  read,
  startDraft,
  toast,
} from './store'

// Where each Bot last started a chat, for the project list of a new chat. Kept on this Mac, per gateway.
const storage = 'hq.newChatProjects'
type Saved = Record<string, { last?: string; recent?: string[] }>
export const noProject = ''

function readAll(): Saved {
  try {
    const saved: unknown = JSON.parse(localStorage.getItem(storage) || '{}')
    return saved && typeof saved === 'object' && !Array.isArray(saved) ? (saved as Saved) : {}
  } catch {
    return {}
  }
}
const slot = (profile: string) => JSON.stringify([gatewayScope(get().host, get().gatewayTabs?.id), profile])

export function newChatProjects(profile: string) {
  const { last, recent } = readAll()[slot(profile)] ?? {}
  return {
    last: typeof last === 'string' ? last : undefined,
    recent: Array.isArray(recent) ? recent.filter((key) => typeof key === 'string') : [],
  }
}

export function noteNewChatProject(profile: string, project: string = noProject) {
  const id = slot(profile),
    { [id]: _, ...others } = readAll(),
    { recent } = newChatProjects(profile)
  const next = {
    last: project,
    recent: project ? [project, ...recent.filter((key) => key !== project)].slice(0, 8) : recent,
  }
  try {
    localStorage.setItem(
      storage,
      JSON.stringify(Object.fromEntries([...Object.entries(others).slice(-199), [id, next]])),
    )
  } catch {
    /* A full disk only loses the shortcut. */
  }
}

export const foundFolder = (profile: string, cwd: string) =>
  window.hq.call('foundFolders', { profile }).then(
    (folders) => folderFor(folders, cwd),
    () => undefined,
  )

export const startsInLastProject = () => {
  const { host, prefs } = get()
  return prefs.newChatsIn === 'last' && !prefs.hideSessionProjects && hasProjects(host)
}

/** The Bot's last project while it can still start a chat there. An archived or deleted one is none. */
async function lastProject(profile: string): Promise<ChatProject | undefined> {
  const { last } = newChatProjects(profile)
  const { favoriteProjects, archivedProjects } = get().prefs.sessionPrefs
  if (!last || stringList(archivedProjects).includes(last)) return
  try {
    // Read again, because the project can have been archived or deleted on another device.
    const { projects } = await window.hq.rpc(profile, 'projects.list', { refresh: true })
    const saved = projects.filter((item) => projectKey(item, profile) === last)
    if (saved.length) {
      const open = saved.find((item) => !item.archived)
      return open && { id: open.id, name: open.name, key: last }
    }
    if (isHQ(get().host)) return
    const folder = (await window.hq.call('foundFolders', { profile })).find((item) => item.path === last)
    return folder && (!folder.own || stringList(favoriteProjects).includes(last))
      ? { id: folderDraft(last), name: folder.name, key: last, folder: true }
      : undefined
  } catch {
    return
  }
}

let request = 0
/** Selects the Bot's last project in its new chat. The chat is open meanwhile, with no project. */
async function presetProject(profile: string, carried = false) {
  const key = newDraftKey(profile)
  const draft = get().threads[key]
  // An unsent message from before keeps the place it was written for. `carried` text was typed for this chat.
  if (
    !startsInLastProject() ||
    get().key !== key ||
    !draft ||
    (!carried && (!canStartChat(draft) || draft.draftTitle))
  )
    return
  const token = ++request
  const project = await lastProject(profile)
  if (project && token === request && get().key === key && startsInLastProject())
    changeSessionDraft(key, profile, project, { preset: true, unasked: true })
}

/** New chat, without a project named. Settings decide whether the Bot's last one is selected. */
export function startNewChat(profile: string, place: boolean | 'landing' = false) {
  const { workEdit, guardBotInfoClose } = get()
  if (workEdit) return guardWorkspace(() => startNewChat(profile, place))
  if (guardBotInfoClose) return void guardBotInfo(() => startNewChat(profile, place))
  startDraft(profile, '', undefined, place)
  void presetProject(profile)
}

/** Remembers `project` for the Bot once the draft is in it. It can be refused, to keep a draft or its files. */
export function chooseDraftProject(key: string, profile: string, project?: ChatProject) {
  // An answer still on its way no longer counts.
  request++
  changeSessionDraft(key, profile, project)
  const now = get().threads[get().key]
  if (now?.profile === profile && now.draftProject?.id === project?.id)
    noteNewChatProject(profile, project?.key ?? noProject)
}

// The project stays when the new Bot has it too. With Start new chats in Last used, the Bot's own last one comes first.
export async function changeDraftBot(key: string, profile: string) {
  const token = ++request
  const { noChat, sessionPrompt, sessionOrigin, threads } = get()
  // No Bot is chosen yet, and `key` still names the chat from before.
  if (noChat) {
    changeSessionDraft(key, profile)
    return sessionOrigin?.home ? undefined : presetProject(profile, !!sessionPrompt)
  }
  const draft = threads[key]
  if (!draft) return changeSessionDraft(key, profile)
  const project = draft.draftProject
  const { last } = newChatProjects(profile)
  if (startsInLastProject() && last !== undefined) {
    // The Bot's own unsent message opens first, unless words come along from here.
    const plain = newDraftKey(profile)
    const waiting =
      canStartChat(draft) &&
      (!!read('draft:' + plain, '') || (!!threads[plain] && !canStartChat(threads[plain])))
    if (!project?.key || last === noProject || waiting) {
      changeSessionDraft(key, profile)
      // Words that came along go to the project too. Without any, the Bot's own unsent draft opens and stays.
      return presetProject(profile, !canStartChat(draft))
    }
    const own = await lastProject(profile)
    if (token !== request || get().key !== key) return
    if (own) return changeSessionDraft(key, profile, own, { preset: true })
  }
  if (!project?.key) return changeSessionDraft(key, profile)
  const { key: folder } = project
  const next = await (
    project.folder
      ? window.hq.call('foundFolders', { profile }).then((folders) => {
          const found = folders.find((item) => item.path === folder)
          return found && { id: folderDraft(found.path), name: found.name, key: found.path, folder: true }
        })
      : window.hq.rpc(profile, 'projects.list', {}).then(({ projects }) => {
          const found = projects.find((item) => !item.archived && projectKey(item, profile) === folder)
          return found && { id: found.id, name: found.name, key: folder }
        })
  ).catch(() => {
    toast(uiText('Some Bots couldn’t load projects.'))
    return undefined
  })
  if (token === request && get().key === key) changeSessionDraft(key, profile, next)
}
