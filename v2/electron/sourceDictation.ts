import { LiveWords, type OpenRecognizer } from './liveWords'
import type { WordsInput } from '../src/shared/liveWords'
import type { SourceSpeech } from '../src/shared/sourceSpeech'

/** A recognizer on the conversation's own connection. No ambient service,
 * transcription fallback or renderer-selected destination is accepted. */
export class SourceDictation {
  private words: LiveWords
  private revision?: string
  constructor(private check: () => void, private speech: () => SourceSpeech | undefined, open: OpenRecognizer) {
    this.words = new LiveWords(() => {
      try {
        check()
        const value = speech()
        return value && value.choice !== 'off' && value.revision === this.revision ? value.revision : undefined
      } catch { return undefined }
    }, open)
  }
  close() { this.words.close(); this.revision = undefined }
  async run(q: WordsInput, revision: string) {
    try {
      this.check()
      const value = this.speech()
      if (!value || value.choice === 'off' || value.revision !== revision) throw Error('Start a new recording.')
      if (q.action === 'start') this.revision = revision
      if (this.revision !== revision) throw Error('Start a new recording.')
      const result = await this.words.run(q.action === 'start' ? { ...q, source: value.choice, conversation: false } : q)
      this.check()
      if (this.speech()?.revision !== revision) throw Error('Start a new recording.')
      return result
    } catch (error) { this.close(); throw error }
  }
}
