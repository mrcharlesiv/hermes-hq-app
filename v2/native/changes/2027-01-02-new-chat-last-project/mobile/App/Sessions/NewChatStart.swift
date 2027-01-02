// Settings › Chat › Sending & New Chats › Start New Chats In. No Project is the default. Last Used selects, in the New Chat
// screen of Sessions, the project each Bot last started in (`NewChatLast`). On this device only, as that memory is.

import Foundation

@MainActor enum NewChatStart {
    static let key = "hqn.newChat.startsIn"
    /// The stored word for Last Used. Anything else is No Project.
    nonisolated static let lastUsed = "last"

    static func usesLast(_ defaults: UserDefaults = .standard) -> Bool { defaults.string(forKey: key) == lastUsed }

    enum Place: Equatable {
        /// The Bot's last project, which can still start a chat.
        case project(String)
        /// The Bot last started in no project.
        case noProject
        /// The Bot's projects are not read yet, so its last one can't be checked.
        case unread
        /// Last Used is off, the Bot has no last project, or it was archived or deleted.
        case asUsual
    }

    static func place(for bot: String, store: SessionStore, defaults: UserDefaults = .standard) -> Place {
        guard usesLast(defaults), store.hqHasProjects,
              let last = NewChatLast.project(for: bot, account: store.account.id, defaults: defaults) else { return .asUsual }
        if last == NewChatLast.none { return .noProject }
        if BotChatProject.startFolder(last, profile: bot, store: store) != nil { return .project(last) }
        return store.projectsByProfile[bot] == nil && !store.archivedProjects.contains(last) ? .unread : .asUsual
    }

    /// Where a Bot's new chat in no project keeps its unsent message (`LiveChatSession.draftScope`).
    nonisolated static func plainScope(_ bot: String, account: String) -> String { "\(account)|\(bot)|new" }

    /// An unsent message in no project stays there, so its chat opens instead of the last project's.
    static func hasPlainDraft(_ bot: String, in center: AttachmentCenter?) -> Bool {
        guard let center else { return false }
        let draft = center.draft(plainScope(bot, account: center.account.id))
        return !draft.text.isEmpty || !draft.attachments.isEmpty
    }

    /// Takes the unsent message along from `scope` to no project. False when one is already there: both stay.
    @discardableResult
    static func takeDraftAlong(_ bot: String, from scope: String, in center: AttachmentCenter?) -> Bool {
        guard let center, !hasPlainDraft(bot, in: center) else { return false }
        center.moveDraft(from: scope, to: plainScope(bot, account: center.account.id))
        return true
    }
}
