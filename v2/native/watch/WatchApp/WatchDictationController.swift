import Observation

@MainActor @Observable final class WatchDictation {
    enum Phase: String, Equatable {
        case idle, listening, countingDown, transcribing, review, cancelled, sent
        var isCapturing: Bool { self == .listening || self == .countingDown }
        var hasBubble: Bool { isCapturing || self == .transcribing }
        var showsComposer: Bool { !hasBubble && self != .review }
    }
    static let bars = 15
    private(set) var phase: Phase = .idle
    private(set) var countdown = WatchSilenceCountdown()
    private(set) var level = 0.0
    private(set) var levels = Array(repeating: 0.0, count: WatchDictation.bars)
    private(set) var failure: WatchDictationFailure?
    /// A capped take is local text, never an implicit send.
    private(set) var draft: String?
    private var engine: (any WatchDictationEngine)?
    private var task: Task<Void, Never>?
    private var verifyTask: Task<Void, Never>?
    private var generation = 0
    private var send: ((String) -> Bool)?
    private var asyncSend: ((String) async -> Bool)?
    private(set) var dispatching = false
    private(set) var draftNotice: String?
    static let notSentNotice = "Not sent. Try again in a moment."

    func start(engine: any WatchDictationEngine, autoSend: Bool = true, send: @escaping (String) -> Void) {
        start(engine: engine, autoSend: autoSend, admitting: { send($0); return true })
    }

    /// The caller captures its owner at recording start and returns true only after local send admission.
    func start(engine: any WatchDictationEngine, autoSend: Bool = true, admitting: @escaping (String) -> Bool) {
        cancel()
        failure = nil
        self.engine = engine
        self.send = admitting
        phase = .listening
        levels = Array(repeating: 0, count: Self.bars)
        let token = generation
        verifyTask = Task { [weak self] in
            do { try await engine.verify() } catch {
                guard let self, self.phase.isCapturing || self.phase == .transcribing else { return }
                self.fail(error, token: token)
            }
        }
        task = Task { [weak self] in
            do { try await engine.prepare() } catch {
                self?.fail(error, token: token)
                return
            }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            for await event in engine.events() {
                guard self.generation == token, self.phase.isCapturing, !Task.isCancelled else { return }
                if autoSend { self.countdown.apply(event) }
                switch event {
                case .speech(let level), .waiting(let level):
                    self.push(level)
                    self.phase = .listening
                case .silence:
                    self.push(0)
                    self.phase = autoSend ? .countingDown : .listening
                case .noSpeech:
                    self.fail(WatchDictationFailure.noSpeech, token: token)
                    return
                }
                if autoSend, self.countdown.shouldSend { self.finish(); return }
            }
            // End of stream is the recorder's 60 s cap, not the person's Send action.
            if self.generation == token, self.phase.isCapturing { self.finish(dispatch: autoSend) }
        }
    }

    /// Transport-aware caller: keep the draft until dispatch, not merely local admission.
    func start(engine: any WatchDictationEngine, autoSend: Bool = true, dispatching: @escaping (String) async -> Bool) {
        start(engine: engine, autoSend: autoSend, admitting: { _ in false })
        asyncSend = dispatching
    }

    private func push(_ value: Double) {
        level = value
        levels.removeFirst()
        levels.append(value)
    }

    func finish() { finish(dispatch: true) }

    private func finish(dispatch: Bool) {
        if dispatch, phase == .review, let draft {
            dispatchDraft(draft)
            return
        }
        guard phase.isCapturing, let engine else { return }
        task?.cancel()
        phase = .transcribing
        let token = generation
        task = Task { [weak self] in
            do {
                let text = try await engine.transcribe()
                guard let self, self.generation == token, !Task.isCancelled else { return }
                self.phase = .review
                self.draft = text
                self.task = nil
                self.engine = nil
                self.verifyTask?.cancel()
                self.verifyTask = nil
                if dispatch { self.dispatchDraft(text) }
            } catch { self?.fail(error, token: token) }
        }
    }

    private func dispatchDraft(_ text: String) {
        guard !dispatching else { return }
        if let asyncSend {
            dispatching = true
            let token = generation
            task = Task { [weak self] in
                let sent = await asyncSend(text)
                guard let self, self.generation == token else { return }
                self.dispatching = false
                self.completeDispatch(sent)
            }
        } else {
            completeDispatch(send?(text) == true)
        }
    }

    private func completeDispatch(_ sent: Bool) {
        guard sent else {
            draftNotice = Self.notSentNotice
            return
        }
        send = nil
        asyncSend = nil
        draft = nil
        draftNotice = nil
        phase = .sent
    }

    func cancel() {
        draftNotice = nil
        engine?.stop()
        engine = nil
        generation += 1
        task?.cancel()
        task = nil
        verifyTask?.cancel()
        verifyTask = nil
        send = nil
        asyncSend = nil
        dispatching = false
        draft = nil
        phase = .cancelled
        countdown = WatchSilenceCountdown()
    }

    func dismissFailure() { failure = nil }

    private func fail(_ error: any Error, token: Int) {
        guard generation == token else { return }
        cancel()
        if error is CancellationError { return }
        failure = (error as? WatchDictationFailure) ?? .recordingFailed("stopped unexpectedly.")
    }
}
