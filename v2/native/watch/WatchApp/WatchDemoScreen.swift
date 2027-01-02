#if DEBUG
import SwiftUI

/// DEBUG launch argument `-WatchDemoScreen <screen>`: production views on the demo fixtures, for repeatable
/// screenshots. Compiled out of Release. Without it, a launch starts with no gateway (`WatchStore.launch`).
enum WatchDemoScreen: String, CaseIterable {
    /// The demo bots list.
    case bots
    case chat, details, thread, working, streaming, approval
    /// Scout's chat ends with a question from the bot, with answers to pick from.
    case question
    /// No gateway from the iPhone yet.
    case empty
    /// The iPhone has only gateways it reaches through SSH.
    case emptySSH
    /// The demo gateway didn't answer (an ordinary address). Try Again answers after a second.
    case unreachable
    /// The demo gateway didn't answer and its address is a tailnet name.
    case unreachableTailscale
    /// Atlas's chat with 250 messages, read a page at a time: opens at the newest 30; scrolling to the top reads more.
    case history
    /// The same chat read up to the 200-message cap, shown from the top (the note that older ones are on the iPhone).
    case historyCap
    /// The same chat scrolled to the top while an older page is on its way (it never arrives): the spinner.
    case historyLoading
    /// A 45-message chat scrolled to the top: the page that arrives holds its first message, so the top says it starts there.
    case historyStart
    /// The same 250-message chat, scrolled to the top, where the older page fails: the message and Try Again.
    case historyError
    /// The watch's Settings (Dictation), opened from the bots list.
    case settings
    /// Atlas's bot menu (a tap on its portrait in the chat): picture, name, model, thinking level.
    case botMenu
    /// The live source on a made-up gateway in the Hermes HQ plugin's format (`WatchDemoLiveAsks`): Scout's chat waits
    /// on a question, Nova's on a command approval; `…Sheet` opens it full screen.
    case liveQuestion, liveQuestionSheet, liveApproval, liveApprovalSheet
    /// A bot's chat opening on a made-up gateway (`WatchDemoChatOpens`).
    case opensLoading, opensFollowing, opensEmpty, opensFailure, opensDraft, opensOutbox
    var isChatOpens: Bool { [.opensLoading, .opensFollowing, .opensEmpty, .opensFailure, .opensDraft, .opensOutbox].contains(self) }
    /// Atlas's thinking gauge, opened from its menu; `-WatchThinking <level>` sets the level it starts at.
    case thinkingGauge
    /// Three demo gateways (Demo, Studio, Lab over SSH) and the gateway list open.
    case gateways
    /// The same, with the list closed after picking Studio: its bots.
    case gatewaySwitched
    /// The same gateways with All Gateways Together on: one carousel, each bot with its gateway under its name.
    case allGateways
    /// Atlas's chat is the rich-content sample (headings, lists, code, quote, link, tables, cards): `rich` shows the first
    /// message from its top, `richScrolled` its lower half, `richTable` the two-column table, `richWide` the five-column
    /// one as cards, `richCards` the alert, draft, product, flight and hotel cards, `richUnsupported` an "Open on iPhone" card.
    case rich, richScrolled, richTable, richWide, richCards, richUnsupported
    /// The bots list with Atlas's chat holding 30 very long Markdown messages (`WatchDemoHeavy`): the performance check.
    /// Tap Atlas to open it; `-WatchPerfLog` prints the main thread's busy time and the parse counts.
    case heavy

    var isRich: Bool { [.rich, .richScrolled, .richTable, .richWide, .richCards, .richUnsupported].contains(self) }
    /// The message a rich screen scrolls to, and where on screen its top or bottom goes.
    var richTarget: (id: String, anchor: UnitPoint)? {
        switch self {
        case .rich: ("rich-1", .top)
        case .richScrolled: ("rich-1", .bottom)
        case .richTable: ("rich-2", .top)
        case .richWide: ("rich-wide", .top)
        case .richCards: ("rich-cards", .top)
        case .richUnsupported: ("rich-unsupported", .top)
        default: nil
        }
    }

    var isGatewayDemo: Bool { [.gateways, .gatewaySwitched, .allGateways, .settings].contains(self) }
    var isLiveAsks: Bool { [.liveQuestion, .liveQuestionSheet, .liveApproval, .liveApprovalSheet].contains(self) }

    /// How many messages Atlas's chat holds on this screen (paged like a gateway's), if it isn't the usual demo.
    var asksQuestion: Bool { self == .question }

    var longHistory: Int? {
        switch self {
        case .history, .historyCap, .historyLoading, .historyError: 250
        case .historyStart: 45
        default: nil
        }
    }

    init?(arguments: [String]) {
        guard let flag = arguments.firstIndex(of: "-WatchDemoScreen"), arguments.indices.contains(flag + 1) else { return nil }
        self.init(rawValue: arguments[flag + 1])
    }

    /// DEBUG `-WatchDictation hermes|device`: the dictation setting the demo's "iPhone" sent.
    static func dictation(_ arguments: [String]) -> WatchDictationSource? {
        guard let flag = arguments.firstIndex(of: "-WatchDictation"), arguments.indices.contains(flag + 1) else { return nil }
        return WatchDictationSource(rawValue: arguments[flag + 1])
    }

    /// DEBUG `-WatchThinking none|minimal|low|medium|high|xhigh|max|ultra`: the level Atlas's chat starts at.
    static func thinking(_ arguments: [String]) -> String? {
        guard let flag = arguments.firstIndex(of: "-WatchThinking"), arguments.indices.contains(flag + 1) else { return nil }
        let level = arguments[flag + 1]
        return WatchThinking.rank(level) == nil ? nil : level
    }

    /// The made-up address each unreachable screen pretends to have dialled; it goes through the real heuristic.
    var host: String? {
        switch self {
        case .unreachable: "hermes.example.com"
        case .unreachableTailscale: "studio.tail1234.ts.net"
        default: nil
        }
    }

    var appState: WatchAppState {
        switch self {
        case .empty: .noGateway
        case .emptySSH: .sshOnly
        case .unreachable, .unreachableTailscale: .noAnswer(from: host)
        case .bots, .chat, .details, .thread, .working, .streaming, .approval, .question, .history, .historyCap, .historyLoading,
             .historyStart, .historyError, .settings, .botMenu,
             .thinkingGauge, .gateways, .gatewaySwitched, .allGateways, .rich, .richScrolled, .richTable, .richWide, .richCards,
             .richUnsupported, .heavy, .liveQuestion, .liveQuestionSheet, .liveApproval, .liveApprovalSheet,
             .opensLoading, .opensFollowing, .opensEmpty, .opensFailure, .opensDraft, .opensOutbox: .bots
        }
    }
}
#endif
