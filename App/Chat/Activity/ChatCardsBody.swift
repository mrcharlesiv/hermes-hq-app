import UIKit

// Cards card on the chat's activity shelf: the Kanban cards this chat started, one row each (the helpers' card's
// sibling). A row names the card and says who runs it and for how long, or what it waits for (dimmed). Cards that
// finished or got blocked are not here: the chat already got their message. Tap opens the card. Read-only here: moving or stopping a card is the task page's job.

final class ChatCardsBody: UIView, ShelfMeasuredBody {
    private var revision = ShelfRevision()
    var layoutRevision: Int { revision.value }
    var onOpen: ((ChatCard) -> Void)?

    private let list = UIStackView()
    private var rows: [String: ChatCardRow] = [:]
    private var lastCards: [ChatCard] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        list.axis = .vertical
        list.spacing = dp(2)
        list.translatesAutoresizingMaskIntoConstraints = false
        addSubview(list)
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: topAnchor, constant: dp(2)),
            list.leadingAnchor.constraint(equalTo: leadingAnchor, constant: dp(6)),
            list.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -dp(6)),
            list.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -dp(8)),
        ])
        accessibilityIdentifier = "chat.cards.list"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(_ cards: [ChatCard], assigneeName: (String) -> String, now: Double) {
        lastCards = cards
        var h = Hasher()
        for c in cards {
            h.combine(c.id); h.combine(c.title); h.combine(c.status); h.combine(c.assignee); h.combine(c.waitingOn)
        }
        revision.note(h.finalize())

        let ids = Set(cards.map(\.id))
        for (id, view) in rows where !ids.contains(id) {
            view.removeFromSuperview()
            rows[id] = nil
        }
        var arranged: [UIView] = []
        for (index, card) in cards.enumerated() {
            let row = rows[card.id] ?? {
                let r = ChatCardRow()
                r.onOpen = { [weak self] card in self?.onOpen?(card) }
                rows[card.id] = r
                return r
            }()
            row.update(card, assigneeName: assigneeName(card.assignee ?? ""), showsDivider: index < cards.count - 1, now: now)
            arranged.append(row)
        }
        if list.arrangedSubviews != arranged {
            for view in list.arrangedSubviews { list.removeArrangedSubview(view); view.removeFromSuperview() }
            for view in arranged { list.addArrangedSubview(view) }
        }
    }

    /// Once a second while the card is open: the run time.
    func tick(now: Double, assigneeName: (String) -> String) {
        for card in lastCards { rows[card.id]?.updateLine(card, assigneeName: assigneeName(card.assignee ?? ""), now: now) }
    }
}

private final class ChatCardRow: ShelfRowControl {
    var onOpen: ((ChatCard) -> Void)?

    private let spinner = GlyphSpinner(style: .braille, color: GlyphFrames.purple, size: HQFont.symbolSize(15, like: .subheadline, cap: 24))
    private let mark = UIImageView()
    private let title = ShelfText.label(ShelfText.footnoteBold, color: ChatPalette.label, lines: 1)
    private let line = ShelfText.label(ShelfText.footnote, color: ChatPalette.label2, lines: 1)
    private let chevron = UIImageView()
    private let col = UIStackView()
    private let divider = UIView()
    private var dividerHeight: NSLayoutConstraint?
    private var card: ChatCard?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        layer.cornerRadius = HQShape.radius(12, .card)
        layer.cornerCurve = .continuous

        spinner.isUserInteractionEnabled = false
        mark.contentMode = .center
        mark.isUserInteractionEnabled = false
        title.lineBreakMode = .byTruncatingTail
        title.isUserInteractionEnabled = false
        line.isUserInteractionEnabled = false

        chevron.image = UIImage(systemName: "chevron.right")
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: HQFont.symbolSize(11, like: .footnote, cap: 18), weight: .semibold)
        chevron.tintColor = ChatPalette.label2.withAlphaComponent(0.6)
        chevron.contentMode = .center
        chevron.isUserInteractionEnabled = false
        chevron.setContentHuggingPriority(.required, for: .horizontal)

        for v: UIView in [title, line] { col.addArrangedSubview(v) }
        col.axis = .vertical
        col.spacing = dp(2)
        col.isUserInteractionEnabled = false

        divider.backgroundColor = ChatPalette.separator
        divider.isUserInteractionEnabled = false

        for v: UIView in [spinner, mark, col, chevron, divider] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let dHeight = divider.heightAnchor.constraint(equalToConstant: HQShape.pixel(traitCollection.displayScale))
        dividerHeight = dHeight
        registerForTraitChanges([UITraitDisplayScale.self]) { (row: ChatCardRow, _) in
            row.dividerHeight?.constant = HQShape.pixel(row.traitCollection.displayScale)
        }
        addTarget(self, action: #selector(rowTapped), for: .touchUpInside)

        NSLayoutConstraint.activate([
            spinner.leadingAnchor.constraint(equalTo: leadingAnchor, constant: dp(10)),
            spinner.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            spinner.widthAnchor.constraint(equalToConstant: dp(16)),
            mark.centerXAnchor.constraint(equalTo: spinner.centerXAnchor),
            mark.centerYAnchor.constraint(equalTo: title.firstBaselineAnchor, constant: -ShelfText.footnote.capHeight / 2),
            col.topAnchor.constraint(equalTo: topAnchor, constant: dp(8)),
            col.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: dp(10)),
            col.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -dp(8)),
            col.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -dp(8)),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -dp(12)),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
            divider.leadingAnchor.constraint(equalTo: col.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -dp(10)),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
            dHeight,
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func rowTapped() {
        guard let card else { return }
        Haptics.play(.selection)
        onOpen?(card)
    }

    func update(_ card: ChatCard, assigneeName: String, showsDivider: Bool, now: Double) {
        self.card = card
        layer.cornerRadius = HQShape.radius(12, .card)
        title.text = card.title.isEmpty ? card.taskId : card.title
        updateLine(card, assigneeName: assigneeName, now: now)
        divider.isHidden = !showsDivider

        // Running looks like a running helper (the same braille spinner); waiting is the same row, dimmed.
        let running = ChatCardRules.isRunning(card.status)
        spinner.isHidden = !running
        mark.isHidden = running
        if !running {
            mark.image = SubagentLook.image(card.waitingOn == nil ? "clock" : "hourglass", size: HQFont.symbolSize(14, like: .footnote, cap: 22))
            mark.tintColor = ChatPalette.label2
        }
        let dim: CGFloat = running ? 1 : 0.6
        for v: UIView in [spinner, mark, col] { v.alpha = dim }

        accessibilityIdentifier = "chat.cards.row.\(card.taskId)"
        accessibilityLabel = title.text
        accessibilityValue = line.text
        accessibilityTraits = .button
        accessibilityHint = "Opens the card"
    }

    func updateLine(_ card: ChatCard, assigneeName: String, now: Double) {
        line.text = ChatCardRules.line(card, assigneeName: assigneeName, now: now)
    }
}
