// Settings › Voice (docs/spec/3x-talk.md §9): the section, its three pages, the gateway keys they list, their words
// and choices as the web app has them (`vendor/.../app/settings/constants.ts` with the phone build's rewrites in
// `build/fe-voice-gates.ts` and `build/fe-platform-gates.ts`, and `src/voice-settings.tsx` for the makers' names), and
// the keys a phone never shows (`build/voice-gates.ts` voiceFieldVisible, row L546).

import Foundation

nonisolated enum VoiceSettingsCatalog {
    static let speechToTextKeys = [
        "stt.enabled", "stt.provider", "stt.local.model", "stt.local.language", "stt.openai.model", "stt.groq.model",
        "stt.mistral.model", "stt.elevenlabs.model_id", "stt.elevenlabs.language_code", "stt.elevenlabs.tag_audio_events",
        "stt.elevenlabs.diarize", "stt.streaming", "stt.echo_transcripts", "voice.max_recording_seconds",
    ]

    static let textToSpeechKeys = [
        "tts.provider", "tts.edge.voice", "tts.openai.model", "tts.openai.voice", "tts.elevenlabs.voice_id", "tts.elevenlabs.model_id",
        "tts.xai.voice_id", "tts.xai.language", "tts.xai.speed", "tts.xai.auto_speech_tags", "tts.xai.optimize_streaming_latency",
        "tts.xai.sample_rate", "tts.xai.bit_rate", "tts.minimax.model", "tts.minimax.voice_id", "tts.mistral.model",
        "tts.mistral.voice_id", "tts.gemini.model", "tts.gemini.voice", "tts.neutts.model", "tts.neutts.device",
        "tts.kittentts.model", "tts.kittentts.voice", "tts.piper.voice", "tts.deepinfra.model", "tts.deepinfra.voice", "voice.auto_tts",
    ]

    /// Between Memory and Advanced, as on the web (`constants.ts:761`); the page titles are the phone build's.
    static let section = ConfigSection(id: "voice", title: String(localized: "Voice"), symbol: "mic", keys: speechToTextKeys + textToSpeechKeys, pages: [
        ConfigPage(section: "voice", id: "conversation", title: String(localized: "Voice Conversation"), symbol: "waveform"),
        ConfigPage(section: "voice", id: "transcription", title: String(localized: "Speech to Text"), symbol: "mic",
                   fields: ["voice.max_recording_seconds"], prefixes: ["stt."]),
        ConfigPage(section: "voice", id: "speech", title: String(localized: "Text to Speech"), symbol: "speaker.wave.2",
                   fields: ["voice.auto_tts"], prefixes: ["tts."]),
    ])

    static let customPages: Set<String> = ["voice.conversation", "voice.transcription", "voice.speech"]

    // MARK: Never shown (row L546)

    /// Wake words, stop words, the engine choice and everything of GPT-Live: no page lists them and search cannot
    /// find them, whatever the gateway's schema says.
    static func isHidden(_ key: String) -> Bool {
        let lower = key.lowercased()
        if lower.contains("wake") || lower.contains("stop_word") { return true }
        if lower == "voice.client_direct" || lower == "voice.voice_chat_mode" { return true }
        return lower == "voice.gpt_live" || lower.hasPrefix("voice.gpt_live.")
    }

    // MARK: One provider's fields at a time (`voice-provider-fields.tsx`)

    /// `stt.openai.model` belongs to (`stt`, `openai`); `stt.enabled` and `tts.provider` to nobody.
    static func provider(of key: String) -> (group: String, provider: String)? {
        let parts = key.split(separator: ".").map(String.init)
        guard parts.count >= 3, parts[0] == "stt" || parts[0] == "tts" else { return nil }
        return (parts[0], parts[1])
    }

    /// A provider's fields show only while that provider is the one selected.
    static func isShown(_ key: String, config: JSONValue?) -> Bool {
        guard !isHidden(key) else { return false }
        guard let owner = provider(of: key) else { return true }
        let selected = config.flatMap { ConfigPath.get($0, "\(owner.group).provider") }
        return ConfigText.text(selected).trimmingCharacters(in: .whitespaces).lowercased() == owner.provider
    }

    /// The keys of `page` that are not shown now.
    static func hiddenNow(on page: ConfigPage, config: JSONValue?) -> Set<String> {
        Set(section.keys.filter { page.contains($0) && !isShown($0, config: config) })
    }

    // MARK: Numbers with a range

    static let recordingLimit = 1...600

    /// Why a typed number is refused, or nil when it is fine.
    static func numberProblem(key: String, value: Double) -> String? {
        guard key == "voice.max_recording_seconds" else { return nil }
        let whole = value.rounded(.towardZero)
        guard value.isFinite, value == whole,
              value >= Double(recordingLimit.lowerBound), value <= Double(recordingLimit.upperBound) else {
            return String(localized: "Type a whole number from 1 to 600.")
        }
        return nil
    }

    // MARK: Words

    /// The name on the Home Screen (the web's copy says "Hermes HQ"; this build says its own name).
    static let appName = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "HQ"

    static let labels: [String: String] = [
        "stt.enabled": String(localized: "Speech to Text"),
        "stt.provider": String(localized: "Speech to Text Provider"),
        "stt.local.model": String(localized: "Local Transcription Model"),
        "stt.local.language": String(localized: "Transcription Language"),
        "stt.openai.model": String(localized: "OpenAI STT Model"),
        "stt.groq.model": String(localized: "Groq STT Model"),
        "stt.mistral.model": String(localized: "Mistral STT Model"),
        "stt.elevenlabs.model_id": String(localized: "ElevenLabs STT Model"),
        "stt.elevenlabs.language_code": String(localized: "ElevenLabs Language"),
        "stt.elevenlabs.tag_audio_events": String(localized: "Tag Audio Events"),
        "stt.elevenlabs.diarize": String(localized: "Speaker Diarization"),
        "stt.streaming": String(localized: "Live Transcription"),
        "stt.echo_transcripts": String(localized: "Echo Transcripts"),
        "voice.max_recording_seconds": String(localized: "Max Dictation Length"),
        "voice.auto_tts": String(localized: "Voice Replies on Messaging Apps"),
        "tts.provider": String(localized: "Text to Speech Provider"),
        "tts.edge.voice": String(localized: "Edge Voice"),
        "tts.openai.model": String(localized: "OpenAI TTS Model"),
        "tts.openai.voice": String(localized: "OpenAI Voice"),
        "tts.elevenlabs.voice_id": String(localized: "ElevenLabs Voice"),
        "tts.elevenlabs.model_id": String(localized: "ElevenLabs Model"),
        "tts.xai.voice_id": String(localized: "xAI (Grok) Voice"),
        "tts.xai.language": String(localized: "xAI Language"),
        "tts.xai.speed": String(localized: "xAI Playback Speed"),
        "tts.xai.auto_speech_tags": String(localized: "xAI Auto Speech Tags"),
        "tts.xai.optimize_streaming_latency": String(localized: "xAI Streaming Latency Optimization"),
        "tts.xai.sample_rate": String(localized: "xAI Sample Rate"),
        "tts.xai.bit_rate": String(localized: "xAI Bit Rate"),
        "tts.minimax.model": String(localized: "MiniMax TTS Model"),
        "tts.minimax.voice_id": String(localized: "MiniMax Voice"),
        "tts.mistral.model": String(localized: "Mistral TTS Model"),
        "tts.mistral.voice_id": String(localized: "Mistral Voice"),
        "tts.gemini.model": String(localized: "Gemini TTS Model"),
        "tts.gemini.voice": String(localized: "Gemini Voice"),
        "tts.neutts.model": String(localized: "NeuTTS Model"),
        "tts.neutts.device": String(localized: "NeuTTS Device"),
        "tts.kittentts.model": String(localized: "KittenTTS Model"),
        "tts.kittentts.voice": String(localized: "KittenTTS Voice"),
        "tts.piper.voice": String(localized: "Piper Voice"),
        "tts.deepinfra.model": String(localized: "DeepInfra TTS Model"),
        "tts.deepinfra.voice": String(localized: "DeepInfra Voice"),
    ]

    static let descriptions: [String: String] = [
        "stt.enabled": String(localized: "Turns voice messages and dictation into text."),
        // [words from Hermes] The gateway's own switch for its live speech to text (off unless turned on).
        "stt.streaming": String(localized: "Writes your words while you speak, with OpenAI, xAI or ElevenLabs. Words From Hermes needs it."),
        "stt.echo_transcripts": String(localized: "Post the transcript of each voice message back to the chat."),
        "stt.elevenlabs.language_code": String(localized: "Optional ISO-639-3 language code. Blank lets ElevenLabs auto-detect."),
        // The local block's last field, so this is its footer: where "Local" runs, said once.
        "stt.local.language": String(localized: "Local transcribes on \(HostWord.phrase). Leave the language empty to detect it."),
        "voice.max_recording_seconds": String(localized: "Dictation stops and transcribes after this many seconds (up to 600)."),
        "voice.auto_tts": String(localized: "Messaging apps (Telegram, Discord…) answer voice messages with a spoken reply. To hear replies in \(appName), turn on Read Replies Aloud above."),
        "tts.xai.voice_id": String(localized: "xAI voice ID (e.g. eve) or a custom voice ID."),
        "tts.xai.language": String(localized: "The language replies are spoken in. Automatic detects it from the text."),
        "tts.xai.speed": String(localized: "Playback speed. 0.7 = slower, 1.0 = normal, 1.5 = faster."),
        "tts.xai.auto_speech_tags": String(localized: "Let an LLM insert expressive audio tags ([laughing], [sighs]) into the script before synthesis."),
        "tts.xai.optimize_streaming_latency": String(localized: "Latency vs. quality trade-off. 0 = best quality, 2 = lowest latency."),
        "tts.xai.sample_rate": String(localized: "Audio sample rate in Hz. Higher = better quality, larger files."),
        "tts.xai.bit_rate": String(localized: "Audio quality of spoken replies."),
        "tts.neutts.device": String(localized: "Local inference device for NeuTTS."),
    ]

    static let enumOptions: [String: [String]] = [
        "stt.provider": ["local", "groq", "openai", "mistral", "xai", "elevenlabs"],
        "stt.local.model": ["tiny", "base", "small", "medium", "large-v3"],
        "stt.openai.model": ["whisper-1", "gpt-4o-mini-transcribe", "gpt-4o-transcribe", "gpt-transcribe"],
        "stt.mistral.model": ["voxtral-mini-latest", "voxtral-mini-2602"],
        "stt.elevenlabs.model_id": ["scribe_v2", "scribe_v1"],
        "tts.provider": ["edge", "elevenlabs", "openai", "xai", "minimax", "mistral", "gemini", "neutts", "kittentts", "piper"],
        "tts.edge.voice": ["en-US-AriaNeural", "en-US-JennyNeural", "en-US-AndrewNeural", "en-US-BrianNeural", "en-US-GuyNeural",
                           "en-GB-SoniaNeural"],
        "tts.openai.model": ["gpt-4o-mini-tts", "tts-1", "tts-1-hd"],
        "tts.openai.voice": ["alloy", "ash", "ballad", "cedar", "coral", "echo", "fable", "marin", "nova", "onyx", "sage", "shimmer", "verse"],
        "tts.elevenlabs.model_id": ["eleven_v3", "eleven_ttv_v3", "eleven_multilingual_v2", "eleven_turbo_v2", "eleven_turbo_v2_5",
                                    "eleven_flash_v2", "eleven_flash_v2_5"],
        "tts.xai.voice_id": ["eve"],
        "tts.xai.language": ["auto", "en", "es", "fr", "de", "it", "pt", "pt-BR", "nl", "pl", "ru", "uk", "tr", "ar", "hi", "ja", "ko", "zh",
                             "id", "vi", "sv"],
        "tts.minimax.model": ["speech-02-hd", "speech-02-turbo"],
        "tts.mistral.model": ["voxtral-mini-tts-2603"],
        "tts.gemini.model": ["gemini-2.5-flash-preview-tts", "gemini-2.5-pro-preview-tts"],
        "tts.gemini.voice": ["Zephyr", "Puck", "Charon", "Kore", "Fenrir", "Leda", "Orus", "Aoede", "Callirrhoe", "Autonoe", "Enceladus",
                             "Iapetus", "Umbriel", "Algieba", "Despina", "Erinome", "Algenib", "Rasalgethi", "Laomedeia", "Achernar",
                             "Alnilam", "Schedar", "Gacrux", "Pulcherrima", "Achird", "Zubenelgenubi", "Vindemiatrix", "Sadachbia",
                             "Sadaltager", "Sulafat"],
        "tts.neutts.model": ["neuphonic/neutts-air-q4-gguf", "neuphonic/neutts-air-q8-gguf", "neuphonic/neutts-air"],
        "tts.neutts.device": ["cpu", "cuda", "mps"],
        "tts.kittentts.model": ["KittenML/kitten-tts-nano-0.8-int8", "KittenML/kitten-tts-micro-0.8-int8", "KittenML/kitten-tts-mini-0.8-int8"],
        "tts.kittentts.voice": ["Jasper"],
        "tts.piper.voice": ["en_US-lessac-medium", "en_US-amy-medium", "en_US-ryan-high", "en_GB-alan-medium"],
    ]

    /// Lists that also take whatever the gateway's schema adds (a provider installed on the gateway, DeepInfra).
    static let schemaExtendedKeys: Set<String> = ["tts.provider", "stt.provider"]

    /// Every voice and model name is open-world: a value the lists do not know is shown and kept, never replaced.
    static let freeInputKeys: Set<String> = [
        "tts.edge.voice", "tts.openai.model", "tts.openai.voice", "tts.elevenlabs.voice_id", "tts.elevenlabs.model_id", "stt.openai.model",
        "tts.gemini.model", "tts.gemini.voice", "tts.xai.voice_id", "tts.xai.language", "tts.minimax.model", "tts.minimax.voice_id",
        "tts.mistral.model", "tts.mistral.voice_id", "tts.neutts.model", "tts.kittentts.model", "tts.kittentts.voice", "tts.piper.voice",
        "tts.deepinfra.model", "tts.deepinfra.voice", "stt.local.model", "stt.mistral.model", "stt.elevenlabs.model_id",
    ]

    /// Provider names as their makers write them (`VOICE_PROVIDER_LABELS`).
    static let providerLabels: [String: String] = [
        "xai": "xAI", "openai": "OpenAI", "elevenlabs": "ElevenLabs", "groq": "Groq", "mistral": "Mistral",
        "local": String(localized: "Local"), "edge": "Microsoft Edge", "gemini": "Google Gemini", "minimax": "MiniMax",
        "neutts": "NeuTTS", "kittentts": "KittenTTS", "piper": "Piper", "deepinfra": "DeepInfra",
    ]

    static let languageLabels: [String: String] = [
        "auto": String(localized: "Automatic"), "en": String(localized: "English"), "es": String(localized: "Spanish"), "fr": String(localized: "French"), "de": String(localized: "German"), "it": String(localized: "Italian"), "pt": String(localized: "Portuguese"),
        "pt-BR": String(localized: "Portuguese (Brazil)"), "nl": String(localized: "Dutch"), "pl": String(localized: "Polish"), "ru": String(localized: "Russian"), "uk": String(localized: "Ukrainian"), "tr": String(localized: "Turkish"), "ar": String(localized: "Arabic"),
        "hi": String(localized: "Hindi"), "ja": String(localized: "Japanese"), "ko": String(localized: "Korean"), "zh": String(localized: "Chinese"), "id": String(localized: "Indonesian"), "vi": String(localized: "Vietnamese"), "sv": String(localized: "Swedish"),
    ]

    static let optionLabels: [String: [String: String]] = [
        "stt.provider": providerLabels,
        "tts.provider": providerLabels,
        "tts.xai.language": languageLabels,
        "tts.neutts.device": ["cpu": "CPU", "cuda": "CUDA", "mps": "MPS"],
        "stt.local.model": ["tiny": String(localized: "Tiny"), "base": String(localized: "Base"), "small": String(localized: "Small"), "medium": String(localized: "Medium"), "large-v3": String(localized: "Large v3")],
        // Microsoft's voice names read as a name and an accent; the id is what is saved.
        "tts.edge.voice": ["en-US-AriaNeural": "Aria (US)", "en-US-JennyNeural": "Jenny (US)", "en-US-AndrewNeural": "Andrew (US)",
                           "en-US-BrianNeural": "Brian (US)", "en-US-GuyNeural": "Guy (US)", "en-GB-SoniaNeural": "Sonia (UK)"],
    ]

    /// What an empty value means, where it means something (the gateway detects the language).
    static let emptyLabels: [String: String] = [
        "stt.local.language": String(localized: "Automatic"),
        "stt.elevenlabs.language_code": String(localized: "Automatic"),
    ]

    /// The unit a number is shown with on its row.
    static let units: [String: String] = ["voice.max_recording_seconds": "s"]

    // MARK: Grouping a page's fields (UX study #48)

    /// The selected provider's block: the picker and the fields that belong to one provider.
    static func isProviderField(_ key: String) -> Bool {
        key == "stt.provider" || key == "tts.provider" || provider(of: key) != nil
    }

    /// A page's fields in sections, as one inset list rather than a card each: a new section starts where the provider
    /// block starts or ends, and after a field whose description is its section's footer (`closesSection`).
    static func sections<Field>(_ fields: [Field], key: (Field) -> String, closesSection: (Field) -> Bool) -> [[Field]] {
        var sections: [[Field]] = []
        var current: [Field] = []
        var open = true
        for field in fields {
            if let last = current.last, !open || isProviderField(key(last)) != isProviderField(key(field)) {
                sections.append(current)
                current = []
            }
            current.append(field)
            open = !closesSection(field)
        }
        if !current.isEmpty { sections.append(current) }
        return sections
    }

    // MARK: This iPhone's rows (`src/voice-settings.tsx`)

    static let conversationNote = String(localized: "To talk with a bot, \(DeviceWord.tap) Talk, the round button next to the message field.")
    static let howHint = String(localized: "Talking with a bot, voice memos, and what to do when a conversation pauses.")

    // [gpt-live] Voice Model (docs/spec/3x-gpt-live.md §2)
    static func engineTitle(_ engine: TalkEngine) -> String { engine.title }
    static func engineHint(_ engine: TalkEngine) -> String {
        switch engine {
        case .gptLive:
            String(localized: "OpenAI’s GPT-Live model talks with you, answers at once and can be talked over, while Hermes does the work. About 5¢\u{00A0}a\u{00A0}minute.")   // #98: never "a minute." alone on a line
        // [grok-live] (docs/spec/3x-grok-live.md §2)
        case .grokLive:
            String(localized: "Grok talks with you and can be talked over, while your bot does the work. Uses your SuperGrok or X Premium+ login on the computer, never an API\u{00A0}key.")
        case .standard:
            String(localized: "Your speech to text, the bot’s reply, then text to speech.")
        }
    }
    static var engineNote: String { String(localized: "GPT-Live needs an OpenAI key on the bot’s gateway; Grok Live needs the HQ add-on and your Grok login on the computer. If either can’t start, or the connection drops, Talk carries on with Standard. \(DeviceWord.onlyHere)") }
    static let micButtonTitle = String(localized: "Mic Button")
    static func micButtonChoice(_ mode: MicButtonMode) -> String {
        switch mode {
        case .memo: String(localized: "Voice Memo")
        case .dictate: String(localized: "Dictate")
        }
    }
    static let sendOnReleaseTitle = String(localized: "Send on Release")
    static func sendOnReleaseHint(mode: MicButtonMode) -> String {
        switch mode {
        case .memo:
            String(localized: "When this is off, letting go stops the recording so you can play it back before sending.")
        case .dictate:
            String(localized: "When this is off, letting go puts your words in the message box so you can edit them before sending.")
        }
    }
    static let sendOnReleaseHint = sendOnReleaseHint(mode: .memo)
    // [live words] (docs/spec/3x-live-words.md §5)
    static let liveWordsTitle = String(localized: "Words as You Speak")
    static let liveWordsHint = String(localized: "Your words show while you record a voice memo, dictate or talk with a bot, and they’re what gets sent.")
    /// Under the switch: what happens on this device now.
    static func liveWordsNote(on: Bool, readiness: LiveWords.Readiness) -> String {
        let after = String(localized: "Hermes turns your speech into text after you stop.")
        let how: String
        switch (on, readiness) {
        case (false, _): how = String(localized: "Off: \(after)")
        case (true, .downloading): how = String(localized: "This \(DeviceWord.name) is getting its speech model ready. Until then, \(after)")
        case (true, .unavailable): how = String(localized: "This \(DeviceWord.name) can’t show your words as you speak, so \(after)")
        case (true, _): how = String(localized: "This \(DeviceWord.name) turns your speech into text as you talk, so memos, Dictate and Talk skip the speech to text on Hermes.")
        }
        return "\(how) \(DeviceWord.onlyHere)"
    }
    // [words from Hermes] (docs/spec/3x-live-words.md §2.3) Where the words come from: one row under the switch.
    static let wordsFromTitle = String(localized: "Words From")
    static func wordsFromChoice(_ source: LiveWordsSource) -> String {
        switch source {
        case .device: String(localized: "This \(DeviceWord.name)")
        case .hermes: "Hermes"
        }
    }
    /// Under the rows when Hermes is chosen: what happens now. `offered` is what the gateway's settings say about its
    /// live speech to text (nil: not read yet).
    static func wordsFromHermesNote(offered: Bool?) -> String {
        let how = offered == false
            ? String(localized: "Live Transcription is off on Hermes, so this \(DeviceWord.name) writes your words. Turn it on in Speech to Text.")
            : String(localized: "Hermes writes your words as you record a memo or dictate, in the language set in its Speech to Text settings. If it can’t, or in Talk, your speech is transcribed when you stop.")
        return "\(how) \(DeviceWord.onlyHere)"
    }
    /// This device's words: the language it listens for. Automatic is the person's languages, in the phone's order.
    static let wordsLanguageTitle = String(localized: "Language")
    static let wordsLanguageAutomatic = String(localized: "Automatic")
    /// The Automatic choice, naming the language it listens for now.
    static func wordsLanguageAutomatic(_ language: String?) -> String {
        guard let language, !language.isEmpty else { return wordsLanguageAutomatic }
        return "\(wordsLanguageAutomatic) (\(language))"
    }
    // [more accurate words] (docs/spec/3x-live-words.md §2.2)
    static let betterWordsTitle = String(localized: "More Accurate Words")
    static let betterWordsHint = String(localized: "A larger speech model on this \(DeviceWord.name) gets more of your words right. English only.")
    /// Under the Live Words switches, after `liveWordsNote`: where the larger model stands (nil: nothing to say).
    static func betterWordsNote(on: Bool, readiness: ParakeetWords.Readiness) -> String? {
        guard on else { return nil }
        switch readiness {
        case .unknown, .checking, .ready: return nil
        case .waitingForWiFi: return String(localized: "The larger speech model (\(ParakeetWords.downloadSize)) downloads on Wi-Fi.")
        case .downloading(let percent): return String(localized: "Downloading the larger speech model (\(ParakeetWords.downloadSize)): \(percent)%.")
        case .loading: return String(localized: "Getting the larger speech model ready.")
        case .unavailable(let why):
            return why == "English only" ? String(localized: "The larger speech model hears English only, so this \(DeviceWord.name) uses its built-in one.")
                : String(localized: "The larger speech model isn’t available now, so this \(DeviceWord.name) uses its built-in one.")
        }
    }
    // [live words] Word Fixes (spec 3x-live-words §5): fixes learned from memos fixed in review, and added here.
    static let wordFixesTitle = String(localized: "Word Fixes")
    static let addWordFixTitle = String(localized: "Add Word Fix")
    static func wordFixesValue(_ count: Int) -> String? { count == 0 ? nil : "\(count)" }
    static func wordFixHeard(_ heard: String) -> String { String(localized: "Heard as “\(heard)”") }
    static var wordFixesNote: String {
        String(localized: "Words you fix in a voice memo before you send it are kept here, and written that way the next time you speak. Your bots’ names, Hermes and Claude Code are always spelled right, and “uh” and “um” are left out. \(DeviceWord.onlyHere)")
    }
    static var wordFixesEmpty: String {
        String(localized: "No fixes yet. To fix a word, stop a voice memo before sending it, then \(DeviceWord.tap) its words. Your bots’ names, Hermes and Claude Code are always spelled right, and “uh” and “um” are left out.")
    }
    static let addWordFixNote = String(localized: "Whenever you say the first, the second is written instead.")
    static let diagnosticsHint = String(localized: "Test the microphone, playback and transcription, and copy what \(DeviceWord.system) reports about audio.")
    static var readRepliesHint: String { String(localized: "Speaks each new reply in the chat on screen with the voice below. A voice conversation always speaks its replies. \(DeviceWord.onlyHere)") }

    static func memoNote(sendOnRelease: Bool) -> String {
        // [mac] Stress test 2026-10-28 #27: a mouse clicks and holds, and a Mac has no on-screen keyboard: its
        // Dictation types by voice.
        if DeviceWord.isMac {
            return sendOnRelease
                ? String(localized: "Voice memos: click and hold the mic to record, let go to send. Click it to record hands-free. Type by voice with macOS Dictation.")
                : String(localized: "Voice memos: click and hold the mic to record, let go to play it back before you send. Click it to record hands-free. Type by voice with macOS Dictation.")
        }
        return sendOnRelease
            ? String(localized: "Voice memos: hold the mic to record, let go to send. \(DeviceWord.Tap) it to record hands-free. Type by voice with the keyboard’s mic.")
            : String(localized: "Voice memos: hold the mic to record, let go to play it back before you send. \(DeviceWord.Tap) it to record hands-free. Type by voice with the keyboard’s mic.")
    }

    static func micNote(mode: MicButtonMode, sendOnRelease: Bool) -> String {
        switch mode {
        case .memo:
            return memoNote(sendOnRelease: sendOnRelease)
        case .dictate:
            if DeviceWord.isMac {
                return sendOnRelease
                    ? String(localized: "Dictate: click and hold the mic to speak, let go to send. Click it to dictate hands-free. Record a voice memo anytime from\u{00A0}+.")
                    : String(localized: "Dictate: click and hold the mic to speak, let go to edit your words in the message box before sending. Click it to dictate hands-free. Record a voice memo anytime from\u{00A0}+.")
            }
            return sendOnRelease
                ? String(localized: "Dictate: hold the mic to speak, let go to send. \(DeviceWord.Tap) it to dictate hands-free. Record a voice memo anytime from\u{00A0}+.")
                : String(localized: "Dictate: hold the mic to speak, let go to edit your words in the message box before sending. \(DeviceWord.Tap) it to dictate hands-free. Record a voice memo anytime from\u{00A0}+.")
        }
    }

    /// The phone's own rows in Settings search; each opens its page.
    static let searchRows: [SettingsSearchEntry] = [
        .init(id: "app:read-replies", label: String(localized: "Read Replies Aloud"), context: String(localized: "Text to Speech"),
              keywords: ["read aloud", "speak replies", "auto speak", "voice", "tts"], target: .page("voice.speech")),
        .init(id: "app:reply-voice", label: String(localized: "\(DeviceWord.name) Voice"), context: String(localized: "Text to Speech"),
              keywords: ["read aloud", "voice", "on-device voice", "computer voice", "tts", "speech"], target: .page("voice.speech")),
        .init(id: "app:voice-diagnostics", label: String(localized: "Voice Diagnostics"), context: String(localized: "Voice Conversation"),
              keywords: ["microphone test", "playback", "transcription", "audio report", "voice"], target: .page("voice.conversation")),
        .init(id: "app:mic-button", label: String(localized: "Mic Button"), context: String(localized: "Voice Conversation"),
              keywords: ["voice memo", "dictate", "dictation", "microphone", "composer", "mic"], target: .page("voice.conversation")),
        .init(id: "app:send-on-release", label: String(localized: "Send on Release"), context: String(localized: "Voice Conversation"),
              keywords: ["send memo on release", "voice memo", "dictate", "hold to record", "review", "mic"], target: .page("voice.conversation")),
        .init(id: "app:how-voice-works", label: String(localized: "How Voice Works"), context: String(localized: "Voice Conversation"),
              keywords: ["talk", "voice conversation", "help", "memo"], target: .page("voice.conversation")),
    ]
}
