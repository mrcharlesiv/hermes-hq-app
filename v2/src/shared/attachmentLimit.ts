import { uiText } from './localization'
import type { Attachment } from './types'

// Native Chat supports sixteen references. The Share extension and
// hosted rooms have independent payload contracts and smaller limits.
export const maxChatFiles = 16
export const attachmentMessages = {
  count: 'Attach up to %@ files at a time.',
  custom: 'This file exceeds the %@ MB limit on this computer. Change Largest attachment in Settings or choose a smaller file.',
  maximum: 'Choose a file up to %@ MB.',
}
export const chatFileLimitMessage = uiText(attachmentMessages.count).replace('%@', String(maxChatFiles))
export const defaultAttachmentMB = 100
export const megabyte = 1024 * 1024

export function validAttachmentMB(value: unknown): value is number {
  return typeof value === 'number' && Number.isInteger(value) && value >= 1 && value <= defaultAttachmentMB
}

export function attachmentLimitError(bytes: number, limit = defaultAttachmentMB) {
  if (bytes > limit * megabyte)
    return uiText(limit < defaultAttachmentMB ? attachmentMessages.custom : attachmentMessages.maximum)
      .replace('%@', String(limit))
}

export function draftLimitError(files: Attachment[], limit = defaultAttachmentMB) {
  for (const file of files) {
    const message = attachmentLimitError(file.bytes, limit)
    if (message) return message
  }
}
