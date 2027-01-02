import Foundation
import Synchronization

/// One engine start and the tap it installs.
nonisolated final class TalkInputAttempt: Sendable {
    let core: TalkCaptureCore
    private let received = Mutex(false)

    init(_ core: TalkCaptureCore) {
        self.core = core
    }

    func feed(_ samples: UnsafeBufferPointer<Int16>) {
        guard !samples.isEmpty else { return }
        core.feed(samples)
        received.withLock { $0 = true }
    }

    var ready: Bool { received.withLock { $0 } }

    static func noAudio(text: (String) -> String = hqText) -> String {
        text("The microphone started but supplied no audio while the route was settling.")
    }

    static func badFormat(_ rate: Double, _ channels: UInt32, text: (String) -> String = hqText) -> String {
        String(format: text("The microphone route has no usable input format (%@ Hz, %@ channels)."), "\(rate)", "\(channels)")
    }

    static func fallback(text: (String) -> String = hqText) -> String { text("Audio operation failed.") }
}
