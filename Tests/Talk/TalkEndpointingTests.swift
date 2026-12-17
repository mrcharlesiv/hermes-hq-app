// How long a pause ends a Talk take, from the words so far (docs/spec/3x-talk.md §4.1.1): 600 ms when they read as finished,
// up to 1,400 ms when they trail off, in English and in Polish; the fixed 1.25 s when no words are known.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("Talk endpointing")
struct TalkEndpointingTests {
    private let prefs = EndpointPrefs()

    private func hold(_ words: String, _ language: EndpointLanguage? = nil) -> Int {
        TalkEndpointing.holdMs(words, prefs: prefs, language: language)
    }

    // MARK: English

    @Test func englishWordsThatSoundFinishedEndAfterTheShortHold() {
        for said in ["What is on my calendar tomorrow", "What's the weather today.", "Thanks, that's all.", "Is it ready?",
                     "Turn off the lights in the kitchen", "Remind me to call the dentist at five"] {
            #expect(hold(said) == 600, "\(said)")
        }
    }

    @Test func englishWordsThatTrailOffWaitTheLongHold() {
        for said in ["What is on my calendar and", "I was wondering about the", "so um", "tell me about your", "Is it ready, but",
                     "I think that", "I mean, like", "Turn it off because", "Check the build and then"] {
            #expect(hold(said) == 1_400, "\(said)")
        }
    }

    @Test func aSentenceNeedsItsEndOrAnOpeningThatIsACommand() {
        #expect(hold("I had a long day") == 1_400, "no full stop and not a question or command: it may go on")
        #expect(hold("I had a long day.") == 600)
        #expect(hold("Well,") == 1_400, "a comma promises more")
        #expect(hold("Let me think…") == 1_400)
        #expect(hold("Then — ") == 1_400)
    }

    @Test func aPossessiveEndingIsNotATrailingWord() {
        #expect(hold("Show me John's") == 600, "the 's is dropped: \"show\" opens a command and \"john\" is not a joining word")
        #expect(TalkEndpointing.words("Where's the dog's bowl") == ["where", "the", "dog", "bowl"])
    }

    @Test func aBareStopPhraseDoesNotEndTheTake() {
        let stop: (String) -> Bool = { TalkStopWord.isStop($0) }
        #expect(TalkEndpointing.holdMs("Stop.", prefs: prefs, language: .english, isStopPhrase: stop) == 1_400)
        #expect(TalkEndpointing.holdMs("Stop. Actually, what is the time.", prefs: prefs, language: .english, isStopPhrase: stop) == 600)
    }

    // MARK: Polish

    @Test func polishWordsThatSoundFinishedEndAfterTheShortHold() {
        for said in ["Jaka jest dzisiaj pogoda?", "Sprawdź mój kalendarz na jutro", "Ustaw budzik na siódmą", "Dziękuję.",
                     "Kto dzwonił do mnie wczoraj", "Wyślij wiadomość do Anny", "Pokaż mi pliki z tego tygodnia", "Cześć, to wszystko."] {
            #expect(hold(said) == 600, "\(said)")
        }
    }

    @Test func polishWordsThatTrailOffWaitTheLongHold() {
        // The conjunctions, fillers and prepositions of the owner's list, each at the end of a thought that goes on.
        for word in ["i", "ale", "czy", "że", "to", "no", "yy", "ee", "w", "z", "na", "do", "oraz", "bo", "który", "która", "żeby",
                     "albo", "lub", "więc", "jeśli", "ponieważ", "przez", "dla", "mój", "jego", "ze", "po", "o", "u", "od", "za"] {
            #expect(hold("Sprawdź kalendarz \(word)", .polish) == 1_400, "…\(word)")
            #expect(hold("Chciałbym zapytać o \(word).", .polish) == 1_400, "…\(word). (a full stop after a joining word is a hesitation)")
        }
        #expect(hold("Jaki jest dzisiaj dzień tygodnia i") == 1_400)
        #expect(hold("Chciałbym zapytać o to, że") == 1_400)
        #expect(hold("Yyy…") == 1_400)
        #expect(hold("Ustaw budzik na") == 1_400)
    }

    @Test func polishWordsWithTheirOwnLettersAreNotReadAsEnglish() {
        // "to" ends the thought in Polish; it is not an English joining word, and "the" is not Polish.
        #expect(hold("Zapytam o to", .polish) == 1_400)
        #expect(hold("Zapytam o to") == 1_400)
        #expect(hold("Otwórz Slack i") == 1_400, "Polish with an English term")
        #expect(hold("Otwórz Slack i Notion") == 600, "…and a finished one")
        #expect(hold("Sprawdź czy build jest zielony") == 600)
    }

    @Test func polishQuestionOpenersEndTheTakeWithoutAQuestionMark() {
        for said in ["Czy dzisiaj będzie padać", "Jak się nazywa ta piosenka", "Gdzie jest najbliższa apteka", "Dlaczego to nie działa",
                     "Ile kosztuje bilet", "Który jest dzisiaj dzień"] {
            #expect(hold(said) == 600, "\(said)")
        }
    }

    @Test func aPolishSentenceWithoutAnOpenerOrAnEndMayGoOn() {
        #expect(hold("Wczoraj byłem w sklepie") == 1_400)
        #expect(hold("Wczoraj byłem w sklepie.") == 600)
    }

    // MARK: Language

    @Test func theLanguageComesFromTheWordsThenTheDevice() {
        #expect(EndpointLanguage.detect("Zażółć gęślą jaźń", preferred: ["en-US"]) == .polish, "Polish letters")
        #expect(EndpointLanguage.detect("Czy jest już gotowe", preferred: ["en-US"]) == .polish, "more Polish words")
        #expect(EndpointLanguage.detect("What is the weather", preferred: ["pl-PL"]) == .english, "more English words")
        #expect(EndpointLanguage.detect("Slack", preferred: ["pl-PL"]) == .polish, "too little to tell: the device's first language")
        #expect(EndpointLanguage.detect("Slack", preferred: ["en-GB", "pl-PL"]) == .english)
        #expect(EndpointLanguage.detect("", preferred: []) == .english)
    }

    // MARK: The windows

    @Test func noWordsKeepTheFixedWindow() {
        #expect(TalkEndpointing.holdMs("", prefs: prefs) == TalkConfig.silenceDefaultMs)
        #expect(TalkEndpointing.holdMs("   \n", prefs: prefs) == 1_250)
        #expect(TalkEndpointing.holdMs("", prefs: EndpointPrefs(fallbackMs: 2_000)) == 2_000)
    }

    @Test func aWindowThePersonSetOnHermesWinsOverTheWords() {
        let set = EndpointPrefs(fixedMs: 2_500)
        #expect(TalkEndpointing.holdMs("What is the time.", prefs: set) == 2_500)
        #expect(TalkEndpointing.holdMs("and", prefs: set) == 2_500)
        #expect(TalkEndpointing.holdMs("", prefs: set) == 2_500)
    }

    @Test func theHoldsComeFromHermesSettingsAndTheLongOneIsNeverShorter() {
        let custom = EndpointPrefs(endpointMs: 800, endpointMaxMs: 2_000)
        #expect(TalkEndpointing.holdMs("Is it ready?", prefs: custom) == 800)
        #expect(TalkEndpointing.holdMs("Is it ready and", prefs: custom) == 2_000)
        let odd = EndpointPrefs(endpointMs: 900, endpointMaxMs: 500)
        #expect(TalkEndpointing.holdMs("Is it ready and", prefs: odd) == 900)
    }

    @Test func theConfigReadsTheEndpointHoldsAndWhetherTheSilenceWasSet() {
        let untouched = TalkConfig(config: ["voice": ["silence_duration": 3.0]], defaults: ["voice": ["silence_duration": 3.0]])
        #expect(untouched.endpointMs == 600 && untouched.endpointMaxMs == 1_400 && !untouched.silenceIsSet)
        #expect(untouched.silenceMs == TalkConfig.silenceDefaultMs)
        let set = TalkConfig(config: ["voice": ["silence_duration": 2.0, "endpoint_ms": 700, "endpoint_max_ms": 1_900]],
                             defaults: ["voice": ["silence_duration": 3.0]])
        #expect(set.silenceIsSet && set.silenceMs == 2_000)
        #expect(set.endpointMs == 700 && set.endpointMaxMs == 1_900)
        let crossed = TalkConfig(config: ["voice": ["endpoint_ms": 3_000, "endpoint_max_ms": 1_000]])
        #expect(crossed.endpointMaxMs == 3_000, "the long hold is never shorter than the short one")
        let wild = TalkConfig(config: ["voice": ["endpoint_ms": 5, "endpoint_max_ms": 900_000]])
        #expect(wild.endpointMs == 100 && wild.endpointMaxMs == 10_000)
        #expect(TalkConfig().endpointMs == 600 && TalkConfig().endpointMaxMs == 1_400 && !TalkConfig().silenceIsSet)
    }
}

@Suite("Talk words from Hermes")
struct TalkConversationWordsTests {
    @Test func talkAsksForAConversationWhichHasItsOwnSwitch() {
        // `voice.streaming_stt` is auto unless turned off, whatever `stt.streaming` says for dictation.
        let on: JSONValue = ["stt": ["provider": "xai"], "voice": [:]]
        #expect(GatewayWordsWire.offered(config: on, purpose: .conversation) == true)
        #expect(GatewayWordsWire.offered(config: on) == false, "dictation is off until stt.streaming is on")
        #expect(GatewayWordsWire.offered(config: ["stt": ["provider": "xai"], "voice": ["streaming_stt": "auto"]], purpose: .conversation) == true)
        #expect(GatewayWordsWire.offered(config: ["stt": ["provider": "xai"], "voice": ["streaming_stt": "on"]], purpose: .conversation) == true)
        #expect(GatewayWordsWire.offered(config: ["stt": ["provider": "xai"], "voice": ["streaming_stt": "off"]], purpose: .conversation) == false)
        #expect(GatewayWordsWire.offered(config: ["stt": ["provider": "xai"], "voice": ["streaming_stt": false]], purpose: .conversation) == false)
        #expect(GatewayWordsWire.offered(config: ["stt": ["provider": "local"], "voice": [:]], purpose: .conversation) == false)
        #expect(GatewayWordsWire.offered(config: ["stt": ["provider": "none"]], purpose: .conversation) == false)
        #expect(GatewayWordsWire.offered(config: ["stt": ["enabled": false, "provider": "xai"]], purpose: .conversation) == false)
        #expect(GatewayWordsWire.offered(config: ["stt": [:]], purpose: .conversation) == true, "no stored provider: Hermes picks one")
        #expect(GatewayWordsWire.offered(config: nil, purpose: .conversation) == nil, "not read yet: it is tried")
        #expect(TalkConfig(config: on).conversationWordsOffered == true)
        #expect(TalkConfig().conversationWordsOffered == nil)
    }

    @Test func theSocketIsAskedForAConversationOnlyForTalk() {
        #expect(GatewayWordsWire.Purpose.conversation.query == [URLQueryItem(name: "purpose", value: "conversation")])
        #expect(GatewayWordsWire.Purpose.dictation.query.isEmpty)
    }
}
