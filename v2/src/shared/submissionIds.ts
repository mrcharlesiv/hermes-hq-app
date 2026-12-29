import { displayMetadata } from './reactions'

/** Identity from the gateway, never inferred from displayed words. */
export function submissionIds(row: Record<string, unknown>): string[] {
  const meta = displayMetadata(row.display_metadata)
  const listed = meta.submission_ids ?? row.submission_ids
  return [...new Set([row.input_id,row.submission_id,meta.submission_id,
    ...(Array.isArray(listed) ? listed : [])].filter((id): id is string => typeof id === 'string' && !!id))]
}
