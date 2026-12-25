import Foundation

// [watch] The bot menu (#1149): a tap on the bot's portrait in its chat opens its picture, its name, the model of its
// main chat (its Bot Chat) and that chat's thinking level. The models offered are the favourites starred on the iPhone
// (`ModelPrefs.favorites`, handed over in `WatchAccount.models`); the levels are the ones the picked model takes, on
// the gauge (`WatchGaugeArc`). Compiled into the iPhone app and the watch app; Foundation only.

/// A model the watch can pick for a bot's chat: one of the favourites starred on the iPhone.
nonisolated struct WatchModelChoice: Codable, Hashable, Sendable {
    /// The model id (`claude-opus-5-5`).
    var id: String
    /// As the iPhone's menus name it ("Opus 5.5").
    var name: String
    /// The provider slug (`anthropic`).
    var provider: String
    var providerName: String? = nil
    /// The thinking levels the model takes, as the gateway's catalog lists them (`reasoning_efforts`); nil when it
    /// doesn't say (the whole scale), empty when the model doesn't think at all (`reasoning: false`).
    var efforts: [String]? = nil
    /// Thinking can be turned off (`can_disable_reasoning`; unknown counts as yes, as in the iPhone's menu).
    var canTurnOff = true

    /// The `provider::model` key the iPhone's favourites use.
    var key: String { provider + "::" + id }
    /// The model has thinking levels to pick from.
    var thinks: Bool { efforts.map { !$0.isEmpty } ?? true }

    init(id: String, name: String, provider: String, providerName: String? = nil, efforts: [String]? = nil,
         canTurnOff: Bool = true) {
        self.id = id; self.name = name; self.provider = provider; self.providerName = providerName
        self.efforts = efforts; self.canTurnOff = canTurnOff
    }

    private enum CodingKeys: String, CodingKey { case id, name, provider, providerName, efforts, canTurnOff }

    /// Every field but the id and provider may be missing (a newer or older iPhone).
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        provider = try c.decode(String.self, forKey: .provider)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        providerName = try c.decodeIfPresent(String.self, forKey: .providerName)
        efforts = try c.decodeIfPresent([String].self, forKey: .efforts)
        canTurnOff = try c.decodeIfPresent(Bool.self, forKey: .canTurnOff) ?? true
    }
}

/// A bot's main chat as the menu shows it: its model and its thinking level.
nonisolated struct WatchChatSettings: Hashable, Sendable {
    /// nil while it isn't known (no read answered yet).
    var model: WatchModelChoice?
    /// A level of `WatchThinking.scale` ("none" is off).
    var level: String

    /// The levels the gauge offers for this chat's model.
    var levels: [String] { WatchThinking.levels(for: model) }

    /// Another model picked: its own levels, the level kept when it takes it, else the nearest one it takes.
    func choosing(_ next: WatchModelChoice) -> WatchChatSettings {
        let levels = WatchThinking.levels(for: next)
        return WatchChatSettings(model: next, level: WatchThinking.nearest(level, in: levels) ?? level)
    }
}

/// Thinking levels, in the iPhone's words (`ModelNames.effortLabel`, `ModelPanelModel.effortLine`).
nonisolated enum WatchThinking {
    /// Lowest to highest (`ConfigCopy.reasoningEfforts`); "none" is Off.
    static let scale = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
    /// Hermes' own level when the bot's config sets none (`ModelNames.defaultReasoningEffort`).
    static let fallback = "medium"

    static func rank(_ level: String) -> Int? { scale.firstIndex(of: level) }

    /// "Off", "Extra High"; anything else in words ("extra_deep" → "Extra Deep").
    static func label(_ level: String) -> String {
        switch level {
        case "none": "Off"
        case "minimal": "Minimal"
        case "low": "Low"
        case "medium": "Medium"
        case "high": "High"
        case "xhigh": "Extra High"
        case "max": "Max"
        case "ultra": "Ultra"
        default: level.split(whereSeparator: { $0 == "_" || $0 == "-" }).map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
        }
    }

    /// What a level means, under the gauge.
    static func line(_ level: String) -> String {
        switch level {
        case "none": "Answers straight away"
        case "minimal": "A moment's thought"
        case "low": "Thinks briefly"
        case "medium": "Thinks it through"
        case "high": "Thinks hard"
        case "xhigh": "Thinks very hard"
        case "max": "As hard as it can"
        case "ultra": "Goes all out"
        default: "Thinks at \(label(level))"
        }
    }

    /// The gauge's controls for a model, lowest first: Off when the model can turn thinking off, then the levels it
    /// takes (the whole scale when the catalog doesn't say). None for a model that doesn't think. An unknown model
    /// (nothing read yet) gets the whole scale, as the iPhone's menu does without a catalog.
    static func levels(for model: WatchModelChoice?) -> [String] {
        guard let model else { return scale }
        guard model.thinks else { return [] }
        var levels = model.canTurnOff ? ["none"] : []
        let offered = (model.efforts ?? Array(scale.dropFirst())).filter { $0 != "none" }
        let known = offered.filter { rank($0) != nil }.sorted { rank($0)! < rank($1)! }
        for level in known + offered.filter({ rank($0) == nil }) where !levels.contains(level) { levels.append(level) }
        return levels
    }

    /// `level` when it is offered, else the offered level nearest to it on the scale (the lower one on a tie). An
    /// unknown level becomes Hermes' default or the nearest to it.
    static func nearest(_ level: String, in levels: [String]) -> String? {
        guard !levels.isEmpty else { return nil }
        if levels.contains(level) { return level }
        let wanted = rank(level) ?? rank(fallback)!
        let ranked = levels.compactMap { l in rank(l).map { (l, $0) } }
        guard let best = ranked.min(by: { a, b in
            let da = abs(a.1 - wanted), db = abs(b.1 - wanted)
            return da == db ? a.1 < b.1 : da < db
        }) else { return levels.first }
        return best.0
    }

    /// A config value as a level (`ModelNames.normalizeConfigEffort`): `false`, "false" and "disabled" are Off;
    /// nil when unset or unreadable.
    static func normalize(_ value: Any?) -> String? {
        if let flag = value as? Bool { return flag ? nil : "none" }
        guard let raw = value as? String else { return nil }
        let level = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if level.isEmpty { return nil }
        return level == "false" || level == "disabled" ? "none" : level
    }
}

/// The thinking gauge's arc: 270°, open at the bottom, from the lower left (7:30 on a clock face) through the top to
/// the lower right (4:30). Its controls sit evenly along it, Off (when there is one) first. Angles are clock angles:
/// degrees clockwise from 12.
nonisolated struct WatchGaugeArc: Sendable, Equatable {
    static let start = 225.0
    static let sweep = 270.0
    /// Closer to the centre than this part of the radius, a touch picks nothing (the accept button is there).
    static let inner = 0.42

    let count: Int

    /// Where control `index` sits along the arc, 0 at the start, 1 at the end; a single control sits at the top.
    func fraction(_ index: Int) -> Double { count <= 1 ? 0.5 : Double(index) / Double(count - 1) }

    func clockAngle(_ index: Int) -> Double {
        (Self.start + Self.sweep * fraction(index)).truncatingRemainder(dividingBy: 360)
    }

    /// The clock angle of a point `dx`, `dy` from the centre (screen coordinates: y grows downward).
    static func clockAngle(dx: Double, dy: Double) -> Double {
        let degrees = atan2(dx, -dy) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    /// The control nearest a clock angle. In the gap under the arc nothing (nil), except within half a step of an end.
    func index(clockAngle: Double) -> Int? {
        guard count > 0 else { return nil }
        var along = (clockAngle - Self.start).truncatingRemainder(dividingBy: 360)
        if along < 0 { along += 360 }
        let step = count > 1 ? Self.sweep / Double(count - 1) : Self.sweep
        let slack = min(step / 2, (360 - Self.sweep) / 2 - 1)
        if along > Self.sweep {
            if along <= Self.sweep + slack { return count - 1 }
            if along >= 360 - slack { return 0 }
            return nil
        }
        guard count > 1 else { return 0 }
        return min(count - 1, Int((along / step).rounded()))
    }

    /// The control a finger at `point` picks on a gauge centred at `center` with this `radius`; nil near the centre
    /// and in the gap under the arc.
    func index(at point: CGPoint, center: CGPoint, radius: Double) -> Int? {
        let dx = Double(point.x - center.x), dy = Double(point.y - center.y)
        guard (dx * dx + dy * dy).squareRoot() >= radius * Self.inner else { return nil }
        return index(clockAngle: Self.clockAngle(dx: dx, dy: dy))
    }

    /// The control the Digital Crown stands on: one detent per control.
    func index(crown value: Double) -> Int {
        guard count > 0, value.isFinite else { return 0 }
        return max(0, min(count - 1, Int(value.rounded())))
    }

    /// Control `index`'s centre on a gauge centred at `center` with this `radius`.
    func point(_ index: Int, center: CGPoint, radius: Double) -> CGPoint {
        let radians = clockAngle(index) * .pi / 180
        return CGPoint(x: center.x + CGFloat(radius * sin(radians)), y: center.y - CGFloat(radius * cos(radians)))
    }
}

/// What the gauge plays on the wrist (mapped to `WKHapticType` in the watch app): a click for each level passed, a
/// rising one from High upwards, a burst at the model's top level, a falling one into Off, success on accept.
nonisolated enum WatchGaugeHaptic: String, Sendable {
    case click, rise, peak, off, accept

    /// The haptic for moving from control `from` to control `to`; nil when nothing moved.
    static func step(from: Int, to: Int, levels: [String]) -> WatchGaugeHaptic? {
        guard from != to, levels.indices.contains(to) else { return nil }
        let level = levels[to]
        if level == "none" { return .off }
        if to > from {
            if to == levels.count - 1 && levels.count > 2 { return .peak }
            if let rank = WatchThinking.rank(level), rank >= WatchThinking.rank("high")! { return .rise }
        }
        return .click
    }
}

/// Why a model or level wasn't changed, in words the watch shows as they are.
nonisolated struct WatchSettingsFailure: Error, Equatable, Sendable {
    var message: String
    static let phoneAway = WatchSettingsFailure(message: "Not changed. Keep your iPhone nearby and try again.")
    static let oldPhone = WatchSettingsFailure(message: "Update HQ on your iPhone to change this.")
    /// The request reached the iPhone and no answer came in time: the change may have been made.
    static let unconfirmed = WatchSettingsFailure(message: "It may not have changed. Open the menu again to check.")
}

/// The bot menu's screen: the menu itself, or the thinking gauge in its place (the Model list is pushed on top).
nonisolated enum WatchBotMenuPhase: String, Sendable {
    case menu, gauge

    /// The Thinking row: the gauge, only for a model that thinks.
    func openingGauge(levels: [String]) -> WatchBotMenuPhase { self == .menu && !levels.isEmpty ? .gauge : self }
    /// Accept, or back without a change.
    func closingGauge() -> WatchBotMenuPhase { .menu }
}

/// The watch asks the iPhone to read or change a bot's chat model and thinking level. A watch app can't open the
/// gateway's WebSocket (TN3135) and the gateway changes a chat's model and level no other way (`config.set` /
/// `session.mutate`), so the iPhone does it the way its chat's model menu does (`ModelSwitcher`). With no model and
/// no level it only reads them.
nonisolated struct WatchRelaySettings: Equatable, Sendable {
    static let kind = "settings"
    var profile: String
    var name: String
    var model: String? = nil
    var provider: String? = nil
    var reasoning: String? = nil
    /// The gateway the bot is on (`WatchAccount.id`): the iPhone changes a chat's model only on its own current
    /// gateway and says so when the watch is on another one. nil from a watch that didn't say.
    var gateway: String? = nil

    var dictionary: [String: Any] {
        var out: [String: Any] = [WatchRelayMessage.kindKey: Self.kind, "profile": profile, "name": name]
        if let gateway { out["gateway"] = gateway }
        if let model, let provider { out["model"] = model; out["provider"] = provider }
        if let reasoning { out["reasoning"] = reasoning }
        return out
    }

    init(profile: String, name: String, model: String? = nil, provider: String? = nil, reasoning: String? = nil,
         gateway: String? = nil) {
        self.profile = profile; self.name = name; self.model = model; self.provider = provider; self.reasoning = reasoning
        self.gateway = gateway
    }

    init?(_ dictionary: [String: Any]) {
        guard dictionary[WatchRelayMessage.kindKey] as? String == Self.kind, let profile = dictionary["profile"] as? String,
              !profile.isEmpty else { return nil }
        let model = (dictionary["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let provider = dictionary["provider"] as? String
        let reasoning = (dictionary["reasoning"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if let reasoning, WatchThinking.rank(reasoning) == nil, reasoning.contains(where: { $0.isWhitespace }) { return nil }
        self.init(profile: profile, name: dictionary["name"] as? String ?? profile, model: model,
                  provider: model == nil ? nil : (provider ?? ""), reasoning: reasoning,
                  gateway: dictionary["gateway"] as? String)
    }

    var reads: Bool { model == nil && reasoning == nil }

    /// The iPhone's answer: the chat's model, provider and level after the change (or as they were read).
    static func reply(model: String, provider: String, reasoning: String) -> [String: Any] {
        ["ok": true, "model": model, "provider": provider, "reasoning": reasoning]
    }

    /// The state in the iPhone's answer; nil for an error or an answer without one.
    static func state(in reply: [String: Any]) -> WatchRelaySettingsState? {
        guard reply["error"] == nil, let model = reply["model"] as? String else { return nil }
        return WatchRelaySettingsState(model: model, provider: reply["provider"] as? String ?? "",
                                       reasoning: reply["reasoning"] as? String ?? "")
    }

    /// The words to show for an iPhone's refusal. An iPhone build without the bot menu refuses every message it
    /// doesn't know with the send relay's "Not sent."
    static func failure(words: String) -> WatchSettingsFailure {
        words == "Not sent." ? .oldPhone : WatchSettingsFailure(message: words)
    }
}

/// A chat's model and level as the iPhone answered them. `reasoning` is a level, or empty for the provider's default.
nonisolated struct WatchRelaySettingsState: Equatable, Sendable {
    var model: String
    var provider: String
    var reasoning: String

    /// As the menu shows it: a starred model when it is one, and a level (the bot's default reads as Medium).
    func settings(favorites: [WatchModelChoice]) -> WatchChatSettings {
        let choice = WatchSettingsWire.choice(model: model, provider: provider, favorites: favorites)
        let level = WatchThinking.normalize(reasoning) ?? WatchThinking.fallback
        return WatchChatSettings(model: choice, level: level)
    }
}

/// The watch's own reads of a chat's model and level over HTTP (no iPhone needed):
///
///   GET /api/sessions/{id}?profile=<bot> → `model`, and `model_config` (a JSON string) with `provider` and
///       `reasoning_config` (`{"enabled": true, "effort": "high"}`, `{"enabled": false}` for Off): the chat as the
///       gateway stored it after its last model or level change (hermes-agent `get_session_detail`,
///       `_persist_live_session_runtime`).
///   GET /api/config?profile=<bot> → `agent.reasoning_effort`: the bot's own level, for a chat that never set one.
nonisolated enum WatchSettingsWire {
    static func sessionPath(_ session: String) -> String {
        "/api/sessions/" + (session.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? session)
    }
    static let configPath = "/api/config"

    /// A chat's stored model and level.
    struct Stored: Equatable, Sendable {
        var model: String
        var provider: String
        /// nil when the chat never set its own (the bot's level applies).
        var level: String?
    }

    /// The chat's model, provider and level from its stored row; nil when it names no model.
    static func session(_ data: Data) -> Stored? {
        guard let row = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let model = (row["model"] as? String)?.trimmingCharacters(in: .whitespaces), !model.isEmpty else { return nil }
        var config: [String: Any] = [:]
        if let text = row["model_config"] as? String, let data = text.data(using: .utf8) {
            config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        } else if let object = row["model_config"] as? [String: Any] {
            config = object
        }
        var level: String?
        if let reasoning = config["reasoning_config"] as? [String: Any] {
            if reasoning["enabled"] as? Bool == false { level = "none" } else { level = WatchThinking.normalize(reasoning["effort"]) }
        }
        return Stored(model: model, provider: config["provider"] as? String ?? "", level: level)
    }

    /// The bot's own level (`agent.reasoning_effort`), nil when unset (Hermes then thinks at Medium).
    static func level(config data: Data) -> String? {
        guard let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let agent = config["agent"] as? [String: Any] else { return nil }
        return WatchThinking.normalize(agent["reasoning_effort"])
    }

    /// A model the chat runs on as the menu shows it: the favourite with that key, else the id as its name.
    static func choice(model: String, provider: String, favorites: [WatchModelChoice]) -> WatchModelChoice {
        if let starred = favorites.first(where: { $0.id == model && ($0.provider == provider || provider.isEmpty) }) {
            return starred
        }
        return WatchModelChoice(id: model, name: model.split(separator: "/").last.map(String.init) ?? model, provider: provider)
    }
}
