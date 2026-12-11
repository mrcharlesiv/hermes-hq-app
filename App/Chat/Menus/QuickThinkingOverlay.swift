// [quick-thinking] Swipe up from the chat message box to adjust the active model's thinking level in one motion.
// Hold and slide left/right to scrub with the full ThinkingDrive (Lightspeed / Afterburner) visuals and revving
// haptics, then release to commit and dismiss; or flick up quickly to pin the compact card open above the composer
// without dismissing the keyboard.

import UIKit

/// What happens when the finger lifts from the swipe-up gesture that opened `QuickThinkingOverlay`.
enum QuickThinkingRelease: Equatable {
    case commitAndClose
    case pinOpen
    case cancelAndClose
}

/// Compact floating thinking-level slider presented above the chat composer.
final class QuickThinkingOverlay: UIView {
    struct Actions {
        var setEffort: (String) async -> Void
        var openFullPanel: (() -> Void)? = nil
        var closed: () -> Void
    }

    static let horizontalDeadzone: CGFloat = 10
    static let holdThreshold: CFTimeInterval = 0.35
    static let radius: CGFloat = MacIdiom.pt(28)
    private static let padX: CGFloat = MacIdiom.pt(16)
    private static let padTop: CGFloat = MacIdiom.pt(12)
    private static let padBottom: CGFloat = MacIdiom.pt(16)
    private static let headerHeight: CGFloat = MacIdiom.pt(22)
    private static let headerGap: CGFloat = MacIdiom.pt(6)
    private static let maxCardWidth: CGFloat = MacIdiom.pt(420)
    private static let sideMargin: CGFloat = MacIdiom.pt(16)

    static func classifyRelease(
        cancelled: Bool,
        didScrubHorizontally: Bool,
        stopChanged: Bool,
        holdDuration: CFTimeInterval
    ) -> QuickThinkingRelease {
        if cancelled { return .cancelAndClose }
        if didScrubHorizontally || stopChanged || holdDuration >= holdThreshold {
            return .commitAndClose
        }
        return .pinOpen
    }

    private let actions: Actions
    private let floorProvider: () -> CGFloat
    private var state: ModelPanelState
    private let modelId: String

    private let dim = UIView()
    private var backdrop: ThinkingBackdrop?
    private let card = BackedGlassCard(effect: UIGlassEffect(style: .regular))
    private let starsView = ThinkingCard()
    private let headerLogo = UIImageView()
    private let headerName = UILabel()
    private let moreButton = UIButton(type: .system)
    let thinking = ThinkingBar()

    private var closing = false
    private(set) var isPinned = false
    private var openedAt: CFTimeInterval = 0
    private var engagedX: CGFloat = 0
    private var lastPanX: CGFloat = 0
    private var didScrubHorizontally = false
    private var initialStop = 0
    private var heldSwipes: [(recognizer: UIGestureRecognizer, wasEnabled: Bool)] = []
    private var keyboardObserver: NSObjectProtocol?

    /// Presents the quick thinking overlay inside `host` directly under `composer`.
    @discardableResult
    static func present(
        in host: UIView,
        under composer: UIView,
        state: ModelPanelState,
        modelId: String,
        pinned: Bool,
        initialPanPoint: CGPoint? = nil,
        floor: @escaping () -> CGFloat,
        actions: Actions
    ) -> QuickThinkingOverlay {
        let overlay = QuickThinkingOverlay(state: state, modelId: modelId, floor: floor, actions: actions)
        overlay.frame = host.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if composer.superview === host {
            host.insertSubview(overlay, belowSubview: composer)
        } else {
            host.addSubview(overlay)
        }
        overlay.holdSwipeBack(true)
        overlay.layoutIfNeeded()
        overlay.open(pinned: pinned, initialPanPoint: initialPanPoint)
        return overlay
    }

    init(state: ModelPanelState, modelId: String, floor: @escaping () -> CGFloat, actions: Actions) {
        self.state = state
        self.modelId = modelId
        self.floorProvider = floor
        self.actions = actions
        super.init(frame: .zero)

        dim.backgroundColor = UIColor { @Sendable traits in
            traits.userInterfaceStyle == .dark ? UIColor.black.withAlphaComponent(0.32) : UIColor.black.withAlphaComponent(0.14)
        }
        dim.alpha = 0
        dim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tappedOutside)))
        addSubview(dim)

        if thinking.drive != .calm, !Theme.isDesktop {
            let sky = ThinkingBackdrop(drive: thinking.drive)
            addSubview(sky)
            backdrop = sky
        }

        card.clipsToBounds = true
        card.accessibilityIdentifier = "quick.thinking"
        addSubview(card)

        starsView.isHidden = Theme.isDesktop || thinking.drive == .calm
        card.contentView.addSubview(starsView)

        headerLogo.contentMode = .scaleAspectFit
        headerLogo.isUserInteractionEnabled = false
        card.contentView.addSubview(headerLogo)

        headerName.font = HQFont.face(ofSize: min(HQFont.preferred(.caption1).pointSize, 15), weight: .medium)
        headerName.textColor = ChatPalette.label2
        headerName.lineBreakMode = .byTruncatingTail
        headerName.isUserInteractionEnabled = false
        card.contentView.addSubview(headerName)

        moreButton.setImage(
            UIImage(systemName: "ellipsis.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)),
            for: .normal
        )
        moreButton.tintColor = ChatPalette.label2
        moreButton.accessibilityLabel = "More model options"
        moreButton.accessibilityIdentifier = "quick.thinking.more"
        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        moreButton.isHidden = actions.openFullPanel == nil
        moreButton.alpha = 0
        card.contentView.addSubview(moreButton)

        thinking.accessibilityIdentifier = "quick.thinking.bar"
        thinking.addTarget(self, action: #selector(levelMoved), for: .valueChanged)
        thinking.addTarget(self, action: #selector(effortChosen), for: .primaryActionTriggered)
        thinking.onDrive = { [weak self] frame, beat in self?.driveMoved(frame, beat) }
        card.contentView.addSubview(thinking)

        let cardPan = UIPanGestureRecognizer(target: self, action: #selector(cardPanned(_:)))
        cardPan.delegate = self
        card.addGestureRecognizer(cardPan)

        applyState(state)
        restyle()

        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitPreferredContentSizeCategory.self]) { (view: QuickThinkingOverlay, _) in
            view.restyle()
            view.setNeedsLayout()
        }

        keyboardObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.closing else { return }
                self.setNeedsLayout()
                UIView.animate(withDuration: HQMotion.move, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.layoutIfNeeded()
                }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        if let keyboardObserver { NotificationCenter.default.removeObserver(keyboardObserver) }
    }

    override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)
        if newSuperview == nil { holdSwipeBack(false) }
    }

    // MARK: State & Look

    private func applyState(_ next: ModelPanelState) {
        state = next
        headerName.text = next.name
        thinking.stops = next.efforts
        let stopIndex = next.efforts.firstIndex(of: next.effort) ?? 0
        thinking.setStop(stopIndex, animated: false)
        thinking.isEnabled = !next.offline
        initialStop = thinking.stop
        starsView.show(level: thinking.level ?? "none", fraction: thinking.levelFraction)
        updateHeaderLogo()
    }

    private func updateHeaderLogo() {
        let side = dp(14)
        headerLogo.image = ProviderLogo.image(provider: state.provider, modelId: modelId, size: side, traits: traitCollection)
    }

    private func restyle() {
        updateHeaderLogo()
        if Theme.isDesktop {
            card.effect = nil
            card.backgroundColor = ChatPalette.editor
            card.layer.borderWidth = HQShape.hairline
            card.layer.borderColor = ChatPalette.strokeSecondary.resolvedColor(with: traitCollection).cgColor
            card.layer.cornerRadius = HQShape.desktopRadius(.card)
            card.layer.cornerCurve = .continuous
            starsView.isHidden = true
        } else {
            if card.effect == nil { card.effect = UIGlassEffect(style: .regular) }
            card.backgroundColor = nil
            card.layer.borderWidth = 0
            card.cornerConfiguration = .capsule(maximumRadius: Self.radius)
            starsView.isHidden = thinking.drive == .calm
        }
    }

    // MARK: Layout

    private func restingCardFrame() -> CGRect {
        let safe = safeAreaInsets
        let availW = max(0, bounds.width - safe.left - safe.right - 2 * Self.sideMargin)
        let cardW = min(Self.maxCardWidth, availW)
        let innerW = max(0, cardW - 2 * Self.padX)
        let barH = thinking.preferredHeight(width: innerW)
        let cardH = Self.padTop + Self.headerHeight + Self.headerGap + barH + Self.padBottom
        let x = safe.left + ((bounds.width - safe.left - safe.right - cardW) / 2).rounded()
        let floorY = floorProvider()
        let topLimit = safe.top + dp(12)
        let y = max(topLimit, floorY - cardH)
        return CGRect(x: x, y: y, width: cardW, height: cardH)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dim.frame = bounds
        backdrop?.frame = bounds
        let target = restingCardFrame()
        let savedTransform = card.transform
        card.transform = .identity
        card.frame = target
        card.transform = savedTransform
        layoutCardContents()
    }

    private func layoutCardContents() {
        let b = card.contentView.bounds
        starsView.frame = b
        let innerW = max(0, b.width - 2 * Self.padX)
        let logoSide = dp(14)
        let headerMidY = Self.padTop + Self.headerHeight / 2
        headerLogo.frame = CGRect(x: Self.padX, y: (headerMidY - logoSide / 2).rounded(), width: logoSide, height: logoSide)

        let moreSide = dp(28)
        let moreRoom: CGFloat = moreButton.isHidden ? 0 : (moreSide + dp(6))
        if !moreButton.isHidden {
            moreButton.frame = CGRect(x: b.width - Self.padX - moreSide + dp(4), y: (headerMidY - moreSide / 2).rounded(), width: moreSide, height: moreSide)
        }
        let nameX = headerLogo.frame.maxX + dp(6)
        let nameW = max(0, b.width - nameX - Self.padX - moreRoom)
        headerName.frame = CGRect(x: nameX, y: Self.padTop, width: nameW, height: Self.headerHeight)

        let barY = Self.padTop + Self.headerHeight + Self.headerGap
        let barH = thinking.preferredHeight(width: innerW)
        thinking.frame = CGRect(x: Self.padX, y: barY, width: innerW, height: barH)
    }

    // MARK: Open / Close

    private func open(pinned: Bool, initialPanPoint: CGPoint?) {
        openedAt = CACurrentMediaTime()
        didScrubHorizontally = false
        initialStop = thinking.stop
        if let point = initialPanPoint {
            engagedX = point.x
            lastPanX = point.x
        }
        Haptics.play(.selection)
        if pinned {
            pinOpen(announce: true)
            thinking.fillUp(after: 0.14)
        } else {
            accessibilityViewIsModal = false
            thinking.beginExternalScrub()
        }
        if HQMotion.reduced {
            card.alpha = 0
            HQMotion.animate(HQMotion.quick) { [self] in
                card.alpha = 1
                dim.alpha = 1
            }
        } else {
            card.alpha = 0
            card.transform = CGAffineTransform(translationX: 0, y: dp(28)).scaledBy(x: 0.94, y: 0.94)
            HQMotion.spring(duration: 0.36, damping: 0.84) { [self] in
                card.alpha = 1
                card.transform = .identity
                dim.alpha = 1
            }
        }
    }

    private func pinOpen(announce: Bool = false) {
        isPinned = true
        accessibilityViewIsModal = true
        if !moreButton.isHidden {
            HQMotion.animate(HQMotion.quick) { self.moreButton.alpha = 1 }
        }
        if announce {
            UIAccessibility.post(notification: .screenChanged, argument: thinking)
        }
    }

    func close(then: (() -> Void)? = nil) {
        guard !closing else { return }
        closing = true
        thinking.endExternalScrub(commit: false)
        holdSwipeBack(false)
        let finish = { [self] in
            removeFromSuperview()
            actions.closed()
            then?()
        }
        if HQMotion.reduced {
            HQMotion.animate(HQMotion.quick, changes: { [self] in
                card.alpha = 0
                dim.alpha = 0
                backdrop?.alpha = 0
            }, completion: { _ in finish() })
        } else {
            HQMotion.spring(duration: 0.28, damping: 0.92, changes: { [self] in
                card.alpha = 0
                card.transform = CGAffineTransform(translationX: 0, y: dp(22)).scaledBy(x: 0.95, y: 0.95)
                dim.alpha = 0
                backdrop?.alpha = 0
            }, completion: { _ in finish() })
        }
    }

    // MARK: External Pan Forwarding

    /// Feeds subsequent events from `ComposerView`'s upward pan gesture while the user keeps holding.
    func updateExternalPan(_ pan: UIPanGestureRecognizer) {
        guard !closing, !isPinned else { return }
        let point = pan.location(in: self)
        switch pan.state {
        case .changed:
            let dx = point.x - lastPanX
            lastPanX = point.x
            if !didScrubHorizontally, abs(point.x - engagedX) >= Self.horizontalDeadzone {
                didScrubHorizontally = true
            }
            if didScrubHorizontally {
                thinking.scrubExternal(byDeltaX: dx)
            }
        case .ended, .cancelled, .failed:
            let decision = Self.classifyRelease(
                cancelled: pan.state != .ended,
                didScrubHorizontally: didScrubHorizontally,
                stopChanged: thinking.stop != initialStop,
                holdDuration: CACurrentMediaTime() - openedAt
            )
            switch decision {
            case .commitAndClose:
                thinking.endExternalScrub(commit: true)
                close()
            case .pinOpen:
                thinking.endExternalScrub(commit: false)
                pinOpen(announce: true)
            case .cancelAndClose:
                thinking.endExternalScrub(commit: false)
                close()
            }
        default:
            break
        }
    }

    // MARK: Actions & Gestures

    @objc private func levelMoved() {
        starsView.show(level: thinking.level ?? "none", fraction: thinking.levelFraction)
    }

    @objc private func effortChosen() {
        guard let level = thinking.level, level != state.effort else { return }
        state.effort = level
        let commit = actions.setEffort
        Task { @MainActor in
            await commit(level)
        }
    }

    private func driveMoved(_ frame: ThinkingFrame, _ beat: ThinkingBeat?) {
        guard let backdrop, !closing, backdrop.window != nil else { return }
        if let beat { return backdrop.beat(beat, frame) }
        backdrop.render(
            frame,
            knob: thinking.convert(frame.knob, to: backdrop),
            card: card.convert(card.bounds, to: backdrop),
            cardRadius: Theme.isDesktop ? HQShape.desktopRadius(.card) : Self.radius
        )
    }

    @objc private func tappedOutside() {
        guard isPinned else { return }
        close()
    }

    @objc private func moreTapped() {
        guard let openFullPanel = actions.openFullPanel else { return }
        Haptics.play(.selection)
        close(then: openFullPanel)
    }

    @objc private func cardPanned(_ pan: UIPanGestureRecognizer) {
        guard isPinned, !closing else { return }
        let y = pan.translation(in: self).y
        switch pan.state {
        case .changed:
            let shift = y > 0 ? y : -sqrt(-y) * 2
            card.transform = CGAffineTransform(translationX: 0, y: shift)
            dim.alpha = max(0.3, 1 - max(0, y) / 280)
        case .ended, .cancelled:
            if y > 56 || pan.velocity(in: self).y > 700 {
                close()
            } else {
                HQMotion.spring(duration: 0.36, damping: 0.84) { [self] in
                    card.transform = .identity
                    dim.alpha = 1
                }
            }
        default:
            break
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        close()
        return true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, pan.view === card else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        guard isPinned, !thinking.keepsTouch else { return false }
        let v = pan.velocity(in: card)
        return v.y > 0 && v.y > abs(v.x)
    }

    // MARK: Navigation swipe-back guard

    private func holdSwipeBack(_ hold: Bool) {
        guard hold else {
            for held in heldSwipes { held.recognizer.isEnabled = held.wasEnabled }
            heldSwipes = []
            return
        }
        guard heldSwipes.isEmpty else { return }
        var responder: UIResponder? = superview
        while let next = responder {
            if let navigation = next as? UINavigationController {
                for recognizer in [navigation.interactivePopGestureRecognizer, navigation.interactiveContentPopGestureRecognizer].compactMap({ $0 }) {
                    heldSwipes.append((recognizer, recognizer.isEnabled))
                    recognizer.isEnabled = false
                }
            }
            responder = next.next
        }
    }
}

extension QuickThinkingOverlay: UIGestureRecognizerDelegate {}
