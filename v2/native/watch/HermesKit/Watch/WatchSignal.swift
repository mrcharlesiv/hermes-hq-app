import Foundation

/// Something that happens once and that others wait for, with a limit: the bar's face has been measured (the chat that
/// is mounting reports it) and the bot's portrait may fly. Waiting returns at the moment `set()` is called, not at the
/// next tick of a polling loop, and never later than `timeout`.
@MainActor final class WatchSignal {
    private(set) var isSet = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func set() {
        isSet = true
        release()
    }

    func reset() { isSet = false }

    /// Returns at once when set; else when `set()` is called, the wait is cancelled, or `timeout` has passed.
    func wait(timeout: Duration) async {
        guard !isSet else { return }
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.release()
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiters.append($0) }
        } onCancel: {
            Task { @MainActor [weak self] in self?.release() }
        }
        timer.cancel()
    }

    private func release() {
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume() }
    }
}
