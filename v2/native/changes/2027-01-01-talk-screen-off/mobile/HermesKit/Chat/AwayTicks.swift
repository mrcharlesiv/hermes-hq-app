// [talk-background] A display link does not fire while the screen is off, so a Talk reply waited for the screen to wake.
// While the app is in the background, the chat Talk listens to is delivered from a short one-shot timer instead. It is
// armed only when something changed, and only Talk's chat has one. What the screen shows still waits for the screen.

import UIKit

final class AwayTicks: NSObject {
    /// Talk passes growing text on at most ten times a second; its first words and the end of a turn go at once.
    static let interval: TimeInterval = 0.05

    private weak var ticker: FrameTicker?
    private var timer: Timer?
    private var isAway = UIApplication.shared.applicationState == .background
    private var isTicking = false
    private var owesScreen = false

    init(ticker: FrameTicker, center: NotificationCenter) {
        self.ticker = ticker
        super.init()
        center.addObserver(self, selector: #selector(left), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(returned), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    /// False on screen, where the display link delivers.
    func arm() -> Bool {
        guard isAway else { return false }
        guard timer == nil else { return true }
        let timer = Timer(timeInterval: Self.interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = Self.interval / 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        return true
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// True while the timer delivers: the chat's rows keep their changes until the app is back.
    func holdsScreenChanges() -> Bool {
        if isTicking { owesScreen = true }
        return isTicking
    }

    private func tick() {
        isTicking = true
        defer { isTicking = false }
        ticker?.fire()
    }

    /// A delivery already waiting for the screen goes out from the timer.
    @objc private func left() {
        isAway = true
        ticker?.arm()
    }

    /// Back on screen, or Talk ended: the display link delivers what is still waiting.
    @objc func returned() {
        isAway = false
        stop()
        if owesScreen {
            owesScreen = false
            ticker?.schedule()
        }
        ticker?.arm()
    }
}
