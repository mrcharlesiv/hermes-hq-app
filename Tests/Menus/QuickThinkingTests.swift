// [quick-thinking] Unit tests for ThinkingBar external scrubbing, QuickThinkingOverlay release classification &
// non-thinking/offline states, and ComposerView's upward pull gate.

import UIKit
import Testing
@testable import HermesHQNative

@Suite("Menus · quick thinking")
struct QuickThinkingTests {
    private static func makeState(efforts: [String] = ["none", "low", "medium", "high", "ultra"],
                                  effort: String = "medium",
                                  offline: Bool = false) -> ModelPanelState {
        ModelPanelState(
            name: "Opus 5.5",
            tag: nil,
            provider: "anthropic",
            facts: [],
            efforts: efforts,
            effort: effort,
            fastSupported: true,
            fastOn: false,
            approvalMode: "smart",
            yolo: false,
            favorites: [],
            recents: [],
            offline: offline
        )
    }

    @MainActor @Test func externalScrubMovesStopAndCommits() {
        let bar = ThinkingBar(frame: CGRect(x: 0, y: 0, width: 320, height: 80))
        bar.stops = ["none", "low", "medium", "high", "ultra"]
        bar.setStop(1, animated: false)
        bar.layoutIfNeeded()

        var valueChanges = 0
        var commits = 0
        bar.addAction(UIAction { _ in valueChanges += 1 }, for: .valueChanged)
        bar.addAction(UIAction { _ in commits += 1 }, for: .primaryActionTriggered)

        bar.beginExternalScrub()
        bar.scrubExternal(byDeltaX: 160)
        #expect(bar.stop > 1, "dragging right advances the thinking level")
        #expect(valueChanges >= 1)
        #expect(commits == 0, "does not commit until finger lifts")

        let chosen = bar.stop
        bar.endExternalScrub(commit: true)
        #expect(bar.stop == chosen)
        #expect(commits == 1, "commits once on release")
    }

    @MainActor @Test func externalScrubCancelRevertsToStartStop() {
        let bar = ThinkingBar(frame: CGRect(x: 0, y: 0, width: 320, height: 80))
        bar.stops = ["none", "low", "medium", "high", "ultra"]
        bar.setStop(2, animated: false)
        bar.layoutIfNeeded()

        var commits = 0
        bar.addAction(UIAction { _ in commits += 1 }, for: .primaryActionTriggered)

        bar.beginExternalScrub()
        bar.scrubExternal(byDeltaX: 180)
        #expect(bar.stop != 2)

        bar.endExternalScrub(commit: false)
        #expect(bar.stop == 2, "cancel restores the original level")
        #expect(commits == 0, "cancel does not commit")
    }

    @Test func releaseClassifierSeparatesHoldSlideFromQuickFlick() {
        #expect(QuickThinkingOverlay.classifyRelease(
            cancelled: true, didScrubHorizontally: true, stopChanged: true, holdDuration: 0.8
        ) == .cancelAndClose)

        #expect(QuickThinkingOverlay.classifyRelease(
            cancelled: false, didScrubHorizontally: true, stopChanged: false, holdDuration: 0.15
        ) == .commitAndClose)

        #expect(QuickThinkingOverlay.classifyRelease(
            cancelled: false, didScrubHorizontally: false, stopChanged: true, holdDuration: 0.12
        ) == .commitAndClose)

        #expect(QuickThinkingOverlay.classifyRelease(
            cancelled: false, didScrubHorizontally: false, stopChanged: false, holdDuration: QuickThinkingOverlay.holdThreshold
        ) == .commitAndClose)

        #expect(QuickThinkingOverlay.classifyRelease(
            cancelled: false, didScrubHorizontally: false, stopChanged: false, holdDuration: 0.12
        ) == .pinOpen)
    }

    @MainActor @Test func composerThinkingPullGateRules() {
        let composer = ComposerView(frame: CGRect(x: 0, y: 0, width: 390, height: 64))
        composer.layoutIfNeeded()
        let centerInSelf = CGPoint(x: composer.bounds.midX, y: composer.bounds.midY)
        let centerInText = composer.convert(centerInSelf, to: composer.textView)

        #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: -400), locationInSelf: centerInSelf, locationInTextView: centerInText),
                "disabled when no handler is installed")

        composer.onThinkingPull = { _ in }
        #expect(composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: -400), locationInSelf: centerInSelf, locationInTextView: centerInText),
                "steep upward pull on message box begins")

        #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: 400), locationInSelf: centerInSelf, locationInTextView: centerInText),
                "downward pull is reserved for keyboard dismiss")

        #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 350, y: -120), locationInSelf: centerInSelf, locationInTextView: centerInText),
                "mostly horizontal drag does not begin")

        composer.memoActive = true
        #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: -400), locationInSelf: centerInSelf, locationInTextView: centerInText),
                "blocked while a voice memo is active")
        composer.memoActive = false

        composer.dictating = true
        #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: -400), locationInSelf: centerInSelf, locationInTextView: centerInText),
                "blocked while dictating")
        composer.dictating = false

        let primaryCenter = CGPoint(x: composer.primaryView.frame.midX, y: composer.primaryView.frame.midY)
        #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: -400), locationInSelf: primaryCenter, locationInTextView: composer.convert(primaryCenter, to: composer.textView)),
                "blocked when starting on the primary button")

        composer.micAvailable = true
        composer.layoutIfNeeded()
        if !composer.mic.isHidden {
            let micCenter = CGPoint(x: composer.mic.frame.midX, y: composer.mic.frame.midY)
            #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: -400), locationInSelf: micCenter, locationInTextView: composer.convert(micCenter, to: composer.textView)),
                    "blocked when starting on the mic button")
        }
    }

    @MainActor @Test func overlayHandlesNoThinkingModelAndOfflineState() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let composer = UIView(frame: CGRect(x: 0, y: 740, width: 390, height: 64))
        host.addSubview(composer)

        let noThinking = QuickThinkingOverlay.present(
            in: host,
            under: composer,
            state: Self.makeState(efforts: [], effort: "none", offline: false),
            modelId: "anthropic/opus-5-5",
            pinned: true,
            floor: { composer.frame.minY - 12 },
            actions: .init(setEffort: { _ in }, closed: {})
        )
        noThinking.layoutIfNeeded()
        #expect(noThinking.thinking.stops.isEmpty)
        #expect(noThinking.isPinned)
        noThinking.removeFromSuperview()

        let offline = QuickThinkingOverlay.present(
            in: host,
            under: composer,
            state: Self.makeState(offline: true),
            modelId: "anthropic/opus-5-5",
            pinned: true,
            floor: { composer.frame.minY - 12 },
            actions: .init(setEffort: { _ in }, closed: {})
        )
        offline.layoutIfNeeded()
        #expect(!offline.thinking.isEnabled)
        offline.removeFromSuperview()
    }
}
