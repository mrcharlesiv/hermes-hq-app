import { randomUUID } from 'node:crypto'
import type { SourceSpeech, SpeechChoice } from '../src/shared/sourceSpeech'

type File = { read(): Record<string, SourceSpeech> | undefined; save(value: Record<string, SourceSpeech>): void; clear(): void }

// A narrow mirror of account-local consent for a source without an open
// window. Old installations have no answer until their owner publishes one.
export class SourceSpeechChoices {
  private values?: Record<string, SourceSpeech>
  constructor(private file: File) {}
  private load() {
    if (!this.values) {
      try { this.values = this.file.read() ?? {} } catch { return {} }
    }
    return this.values
  }
  read(account: string): SourceSpeech | undefined {
    const value = this.load()[account]
    if (!value || !['off', 'mac', 'gateway'].includes(value.choice) || typeof value.revision !== 'string') return
    return { choice: value.choice, revision: value.revision }
  }
  publish(account: string, choice: SpeechChoice): SourceSpeech {
    const values = this.load()
    const previous = this.read(account)
    const value = previous?.choice === choice ? previous : { choice, revision: randomUUID() }
    this.values = { ...values, [account]: value }
    try { this.file.save(this.values) } catch (error) {
      // A revoked choice must never revive from an older persisted mirror.
      this.file.clear()
      throw error
    }
    return value
  }
}
