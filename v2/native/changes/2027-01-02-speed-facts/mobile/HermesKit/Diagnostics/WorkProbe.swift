import Darwin

/// Tells a speed test that a slow piece of work ran, and whether it held the main thread. Tests listen with
/// `WorkProbe.$heard.withValue(log.note) { … }`, which hears that task's work only, so other tests never mix in.
/// Nothing listens in the app, and a release build leaves the calls out.
nonisolated enum WorkProbe {
    nonisolated enum Work: Sendable { case headPicture, headTrace, historyFold, priceCatalogRead }

    @TaskLocal static var heard: (@Sendable (_ work: Work, _ onMain: Bool) -> Void)?

    static func note(_ work: Work) {
        #if DEBUG
        heard?(work, pthread_main_np() != 0)
        #endif
    }
}
