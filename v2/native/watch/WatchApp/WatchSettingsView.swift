import SwiftUI
import WatchKit

/// The watch's own settings: inline requests, auto-send after silence, who turns speech into words.
struct WatchSettingsView: View {
    let store: WatchStore

    var body: some View {
        List {
            Section {
                // The bots screen follows as soon as Settings is left.
                Picker(WatchBotsView.settingTitle, selection: Binding(get: { store.local.botsView }, set: { store.setBotsView($0) })) {
                    ForEach(WatchBotsView.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("watch.settings.botsView")
                // Only the list has groups; the carousel doesn't (the iPhone's choice is the default until one is made here).
                if store.local.botsView == .list {
                    Picker(WatchGroupBy.settingTitle, selection: Binding(get: { store.groupBy }, set: { store.setGroupBy($0) })) {
                        ForEach(WatchGroupBy.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.navigationLink)
                    .accessibilityIdentifier("watch.settings.groupBy")
                }
            }
            // Compact: the four switches are one tight block, no explanatory footers (the hints are for VoiceOver).
            Section {
                Toggle("Approve in the Chat", isOn: Binding(get: { store.local.approvals }, set: { store.setInlineApprovals($0) }))
                    .accessibilityHint("Off: a card that opens the request full screen.")
                    .accessibilityIdentifier("watch.settings.inlineApprovals")
                Toggle("Answer in the Chat", isOn: Binding(get: { store.local.questions }, set: { store.setInlineQuestions($0) }))
                    .accessibilityHint("Off: a card that opens the question full screen.")
                    .accessibilityIdentifier("watch.settings.inlineQuestions")
                Toggle("Auto-Send After Silence", isOn: Binding(get: { store.local.autoSend }, set: { store.setAutoSend($0) }))
                    .accessibilityHint("Off: you tap Send yourself.")
                    .accessibilityIdentifier("watch.settings.autoSend")
                // Only with two gateways to combine; off until the iPhone's switch is on (or this one is flipped).
                if store.offersAllGateways {
                    Toggle(WatchAllGateways.title, isOn: Binding(get: { store.isAllGateways }, set: { store.setAllGateways($0) }))
                        .accessibilityHint("On: the bots of all your gateways in one list, each with its gateway's name. \(store.allChoice.origin)")
                        .accessibilityIdentifier("watch.settings.allGateways")
                }
            }
            Section {
                Picker("Dictation", selection: Binding(get: { store.dictation }, set: { store.chooseDictation($0) })) {
                    ForEach(WatchDictationSource.allCases, id: \.self) { source in
                        Text(source.title).tag(source)
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("watch.settings.dictation")
            } footer: {
                Text(store.dictationChoice.origin)
                    .accessibilityIdentifier("watch.settings.origin")
            }
            // One small row: which transcript a chat opens with, and what the last scrolls measured.
            Section {
                NavigationLink {
                    WatchChatScrollingView(store: store)
                } label: {
                    LabeledContent(WatchChatScrolling.settingTitle, value: store.chatScrolling.title)
                }
                .accessibilityIdentifier("watch.settings.chatScrolling")
            }
            // Which build is on the wrist: small, muted, the last thing in the list.
            if let build = WatchBuildInfo.line() {
                Section {
                    Text(build)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .multilineTextAlignment(.center)
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("watch.settings.version")
                }
            }
        }
        .navigationTitle("Settings")
    }
}
