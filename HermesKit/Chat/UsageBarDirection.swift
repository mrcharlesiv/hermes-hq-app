// [usage-bars] Settings › Appearance › Usage Bars (issue #1242): which way a bar or ring that stands for an allowance
// reads. Show Left (the default, and how the bars always were) draws what is left and drains from the right as the
// allowance is used; Show Used draws what is used and fills from the left. The rule is one place, here, so every bar,
// ring and label (the Usage & Limits page, the Mac sidebar, the Plan tile in the model panel, the billing pages)
// reads the same way.
//
// What does not move with the choice: the warning colours (orange under a quarter left, red under a tenth) are by
// what is LEFT in both modes, so a nearly full "used" bar still turns red. The even-pace tick mirrors with the bar
// (an even pace has used `elapsed` of the allowance, so it sits at `elapsed` when the bar shows used and at
// `1 − elapsed` when it shows left). The context bar in This Chat is not an allowance of a plan: it always shows
// used (how full the window is) and is not part of this setting.

import Foundation

nonisolated enum UsageBarDirection: String, CaseIterable, Identifiable, Sendable {
    case left, used

    var id: String { rawValue }

    /// `UserDefaults` key (synced with the other Appearance settings, `SyncedSettingKeys`).
    static let key = "hqn.usageBars"
    /// Posted when the choice changes on this device or arrives from another one: views drawn by hand redraw.
    static let didChange = Notification.Name("hqn.usageBars.changed")

    /// What the person picked; Show Left until they pick otherwise (an unknown stored value reads as the default).
    static var chosen: UsageBarDirection {
        get { stored(UserDefaults.standard.string(forKey: key)) }
        set {
            guard newValue != chosen else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: key)   // both values stored, as Working Ring's are
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    static func stored(_ raw: String?) -> UsageBarDirection { raw.flatMap(Self.init(rawValue:)) ?? .left }

    /// The picker's words.
    var title: String {
        switch self {
        case .left: "Show Left"
        case .used: "Show Used"
        }
    }

    /// The one word after a figure ("84% left", "16% used").
    var word: String {
        switch self {
        case .left: "left"
        case .used: "used"
        }
    }

    /// What the settings row says under it.
    var note: String {
        switch self {
        case .left: "Bars show what is left of an allowance and drain from right to left as it is used."
        case .used: "Bars show how much of an allowance is used and fill from left to right."
        }
    }

    private static func clamp(_ value: Double) -> Double { value.isNaN ? 0 : max(0, min(1, value)) }

    /// The whole percent left, the one number both words come from, so "84% left" and "16% used" always add to 100.
    static func percentLeft(_ left: Double) -> Int { Int((clamp(left) * 100).rounded()) }

    /// How much of the bar or ring is drawn, 0…1, for `left` of the allowance still left.
    func fill(left: Double) -> Double {
        switch self {
        case .left: Self.clamp(left)
        case .used: 1 - Self.clamp(left)
        }
    }

    /// The figure in the bar's direction ("84%" or "16%").
    func percent(left: Double) -> String {
        let leftPercent = Self.percentLeft(left)
        return "\(self == .left ? leftPercent : 100 - leftPercent)%"
    }

    /// "84% left" or "16% used".
    func text(left: Double) -> String { "\(percent(left: left)) \(word)" }

    /// A money allowance in words, with the amounts the gateway shows: "$7.50 of $10.00 left" or "$2.50 of $10.00 used".
    /// Show Used says the amount spent when the gateway gave it (`spent`), else the share ("25% of $10.00 used"), else
    /// just the share. Show Left reads missing amounts as nothing, as the billing page always has ("" of "" left).
    func amountLine(remaining: String?, spent: String?, total: String?, left: Double) -> String {
        switch self {
        case .left: "\(remaining ?? "") of \(total ?? "") left"
        case .used:
            if let spent, let total { "\(spent) of \(total) used" }
            else if let total { "\(percent(left: left)) of \(total) used" }
            else { text(left: left) }
        }
    }

    /// Where the even-pace tick sits along the bar, 0…1 from the leading edge, when `elapsed` of the window is gone.
    func marker(elapsed: Double) -> Double {
        switch self {
        case .left: 1 - Self.clamp(elapsed)
        case .used: Self.clamp(elapsed)
        }
    }
}
