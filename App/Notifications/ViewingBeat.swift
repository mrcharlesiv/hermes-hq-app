// Reports the chat actually visible, independently of the focused push registrar.
import UIKit
#if targetEnvironment(macCatalyst)
import CoreGraphics
#endif

@MainActor final class ViewingBeat {
    var target: () -> ChatReadReporter.Target? = { nil }
    private let reporter = ChatReadReporter()
    private var timer: Timer?
    private var sending = false
    private var again = false
    private var operation: Task<Void, Never>?
    private var retirements = 0
    /// Injectable app-state sample; production reads actual visibility.
    var active: () -> Bool = { ViewingBeat.inFront && !AppVisibility.shared.isOccludedOrAway }

    func poke() {
        watchFront()
        let desiredInterval: TimeInterval = PowerState.shared.saving ? min(ViewingRules.ttl - 10, ViewingRules.beat * 1.75) : ViewingRules.beat
        if let existing = timer, abs(existing.timeInterval - desiredInterval) > 0.5 {
            existing.invalidate()
            timer = nil
        }
        if timer == nil, active() {
            let timer = Timer(timeInterval: desiredInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            timer.tolerance = 5
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        tick()
    }

    func resume(account: String) { reporter.resume(account: account) }

    /// Fence now, then withdraw after any already-started call finishes.
    /// Callers await this task before shutting down this owner's client/session.
    @discardableResult func retire(account: String) -> Task<Void, Never> {
        reporter.invalidate(account: account, candidate: target())
        retirements += 1
        let previous = operation
        let task = Task { [self] in
            await previous?.value
            await reporter.clear(account: account)
            retirements -= 1
            if retirements == 0 { tick() }
        }
        operation = task
        return task
    }

    /// Full sign-out closes pooled clients as well as the primary client.
    func retireAll() async {
        var accounts = reporter.accounts
        if let candidate = target() { accounts.insert(candidate.client.account.id) }
        // Invalidate every owner before the first suspension.
        let tasks = accounts.map { retire(account: $0) }
        await tasks.last?.value
    }

    static var inFront: Bool {
        #if targetEnvironment(macCatalyst)
        if let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject,
           let active = app.value(forKey: "isActive") as? Bool {
            return active
        }
        #endif
        return UIApplication.shared.applicationState == .active
    }

    private var watching = false
    private var frontObservers: [NSObjectProtocol] = []

    isolated deinit {
        timer?.invalidate()
        for observer in frontObservers { NotificationCenter.default.removeObserver(observer) }
    }

    private func watchFront() {
        guard !watching else { return }
        watching = true
        for name in [AppVisibility.didChange, PowerState.changed] {
            frontObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.poke() }
            })
        }
    }

    private var idle: TimeInterval? {
        #if targetEnvironment(macCatalyst)
        guard let any = CGEventType(rawValue: ~0) else { return nil }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
        #else
        return nil
        #endif
    }

    private func latest() -> ChatReadReporter.Target? {
        let candidate = target()
        return ViewingRules.shown(active: active(), chat: candidate?.chat,
                                  mac: DeviceWord.isMac, idle: idle) == nil ? nil : candidate
    }

    private func tick() {
        guard !sending, retirements == 0 else { again = true; return }
        let candidate = latest()
        guard candidate != nil || reporter.reported != nil else {
            timer?.invalidate()
            timer = nil
            return
        }
        sending = true
        operation = Task { [weak self, reporter] in
            await reporter.update(candidate, latest: { self?.latest() })
            guard let self else { return }
            self.sending = false
            if self.again { self.again = false; self.tick() }
        }
    }

    /// Wait for serialized work, including any coalesced follow-up beat.
    func settle() async {
        repeat { await operation?.value } while sending || retirements > 0
    }
}
