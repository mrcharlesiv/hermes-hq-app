import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct SendWhileBusyTests {
    @Test func migrationKeepsAnExistingImplicitSteerAndNewUsersKeepAutoAcrossLaunches() throws {
        for returning in [false, true] {
            let name = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            let expected: SendWhileBusy = returning ? .steer : .auto
            SendWhileBusy.prepareForLaunch(returningUser: returning, defaults: defaults)
            #expect(SendWhileBusy.chosen(in: defaults) == expected)
            #expect(defaults.object(forKey: SendWhileBusy.key) == nil)
            SendWhileBusy.prepareForLaunch(returningUser: !returning, defaults: defaults)
            #expect(SendWhileBusy.chosen(in: defaults) == expected)
            defaults.set("nonsense", forKey: SendWhileBusy.key)
            #expect(SendWhileBusy.chosen(in: defaults) == expected)
        }
    }

    @Test func savedAndSyncedChoicesBeatTheInstallDefault() throws {
        for mode in SendWhileBusy.allCases {
            let name = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            defaults.set(mode.rawValue, forKey: SendWhileBusy.key)
            SendWhileBusy.prepareForLaunch(returningUser: true, defaults: defaults)
            #expect(SendWhileBusy.chosen(in: defaults) == mode)
            defaults.set("auto", forKey: SendWhileBusy.key)
            #expect(SendWhileBusy.chosen(in: defaults) == .auto)
        }
    }

    @Test func tapAndKeyboardResolveAllThreeModes() {
        #expect(SendWhileBusy.allCases.map(\.title) == ["Auto", "Steer", "Queue"])
        for chosen in SendWhileBusy.allCases {
            #expect(SendWhileBusy.mode(chosen: chosen) == chosen)
            #expect(SendWhileBusy.mode(command: true, chosen: chosen) == (chosen == .queue ? .steer : .queue))
            for picked in SendWhileBusy.allCases {
                #expect(SendWhileBusy.mode(picked: picked, command: true, chosen: chosen) == picked)
                #expect(SendWhileBusy.queues(picked: picked, chosen: chosen) == (picked == .queue))
            }
        }
    }

    @Test func menuAndKeyboardOverridesApplyToOneSendOnly() throws {
        let key = SendWhileBusy.key
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        let composer = ComposerView(frame: .zero)
        composer.offersAuto = true
        var delivered: [SendWhileBusy] = []
        composer.onSend = { [weak composer] _ in
            if let composer { delivered.append(composer.sendMode) }
        }
        for choice in SendWhileBusy.allCases {
            SendWhileBusy.chosen = choice
            for busy in [false, true] {
                composer.isRunning = busy
                let expected: [SendWhileBusy] = busy ? [.auto, .steer, .queue] : [.auto, .steer]
                for mode in expected {
                    composer.text = "example"
                    let actions = try #require(composer.sendOptionsMenu()?.children as? [UIAction])
                    #expect(actions.map(\.accessibilityLabel) == expected.map { Optional($0.title) })
                    let action = try #require(actions.first { $0.accessibilityIdentifier == "composer.send." + mode.rawValue })
                    action.performWithSender(nil, target: nil)
                    #expect(delivered.last == mode)
                    #expect(composer.sendMode == choice && SendWhileBusy.chosen == choice)
                }
                composer.text = "alternate"
                composer.hardwareSend()
                #expect(delivered.last == (choice == .queue ? .steer : .queue))
                composer.text = "default"
                composer.submit()
                #expect(delivered.last == choice)
            }
        }
        #expect(delivered.count == 27)
    }

    @Test func unsupportedChatsAndAttachmentsKeepTheirExistingChoices() {
        #expect(SendWhileBusy.auto.available(allowAuto: false) == .steer)
        let composer = ComposerView(frame: .zero)
        composer.text = "question"
        #expect(composer.sendOptionsMenu() == nil)
        composer.isRunning = true
        #expect(composer.sendOptionsMenu()?.children.count == 2)
        composer.offersAuto = true
        composer.attachmentCount = 1
        #expect(composer.sendOptionsMenu() == nil)
        composer.attachmentCount = 0
        composer.text = "  /help"
        #expect(composer.sendOptionsMenu() == nil)
        composer.text = "/folder/item"
        #expect(composer.sendOptionsMenu()?.children.count == 3)
        composer.offersSteerQueue = false
        #expect(composer.sendOptionsMenu() == nil)
    }

    @Test func itFollowsTheOwnerToTheirOtherDevicesAndCanBeFound() {
        #expect(SyncedSettingKeys.settings.contains(SendWhileBusy.key))
        let entry = SettingsSearch.appRows.first { $0.id == "app:send-while-busy" }
        #expect(entry?.label == "Send While Replying")
        #expect(entry?.target == .root(ChatSettingsRows.sendWhileBusy))
        for query in ["auto", "follow up", "background work", "steer", "queue"] {
            let matches = SettingsSearch.results(query, in: SettingsSearch.appRows).filter { $0.id == entry?.id }
            #expect(matches.count == 1)
        }
        let openClaw = SettingsSearch.appRows(for: .openClaw)
        #expect(!SettingsSearch.results("auto", in: openClaw).contains { $0.id == entry?.id })
    }
}
