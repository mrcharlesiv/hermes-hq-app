// [jobs] Job templates, "Start from" (docs/spec/3x-jobs.md §6.6): the gateway's blueprint catalog
// (`GET /api/cron/blueprints`) decoded leniently, the form's first values (`initialBlueprintValues`, vendor
// app/cron/blueprints.tsx:22-31; example defaults start empty, src/stress-c.tsx:16-21), the words for a choice
// (`templateOptionLabel`, src/audit-c-format.ts:350-363), a field's hint (`templateFieldHelp`, :367-371) and a field
// error without its code (`cleanBlueprintFieldError`, blueprints.tsx:35-37).

import Foundation

nonisolated struct BlueprintField: Hashable, Sendable, Codable, Identifiable {
    var name: String
    var type: String
    var label: String
    var defaultValue: String?
    var options: [String]
    var optional: Bool
    var strict: Bool
    var help: String

    var id: String { name }

    init(name: String, type: String = "text", label: String = "", defaultValue: String? = nil, options: [String] = [],
         optional: Bool = false, strict: Bool = true, help: String = "") {
        self.name = name; self.type = type; self.label = label; self.defaultValue = defaultValue; self.options = options
        self.optional = optional; self.strict = strict; self.help = help
    }

    init?(json: JSONValue) {
        guard case .object = json, let name = json["name"]?.pgString?.pgTrim, !name.isEmpty else { return nil }
        self.name = name
        type = json["type"]?.string?.pgTrim.lowercased() ?? "text"
        label = json["label"]?.pgString?.pgTrim ?? ""
        defaultValue = json["default"]?.pgString
        options = (json["options"]?.array ?? []).compactMap(\.pgString)
        optional = json["optional"]?.bool ?? false
        strict = json["strict"]?.bool ?? true
        help = json["help"]?.pgString ?? ""
    }

    /// The row's label: the field's own, else its name in words.
    var title: String { label.isEmpty ? JobWords.titleCase(name) : label }

    /// The gateway owns the field labels; localize the built-in catalog's known labels (and, when a
    /// label is missing, its known field names) for zh-Hans, like `Blueprint.displayTitle`.
    var displayTitle: String {
        guard Bundle.main.preferredLocalizations.first == "zh-Hans" else { return title }
        if let known = Self.localizedLabel(label) { return known }
        switch name {
        case "time": return String(localized: "What time?")
        case "day": return String(localized: "Which day?")
        case "days", "weekdays": return String(localized: "What days?")
        case "deliver": return String(localized: "Where to deliver?")
        case "recurrence": return String(localized: "Repeat on")
        case "interval_h", "interval_hours", "interval_min", "interval_minutes": return String(localized: "How often?")
        case "start_hour": return String(localized: "Start hour")
        case "end_hour": return String(localized: "End hour")
        case "what", "reminder": return String(localized: "Remind me to…")
        case "habit": return String(localized: "Which habit?")
        case "topic": return String(localized: "Learn about…")
        case "item": return String(localized: "What exactly to watch?")
        case "condition": return String(localized: "Alert me when…")
        case "note", "notes": return String(localized: "Note")
        case "companies", "company": return String(localized: "Companies to watch")
        case "keywords": return String(localized: "Keywords")
        case "bills", "bill", "subscriptions": return String(localized: "Bills to watch")
        case "diet", "dietary": return String(localized: "Dietary needs")
        case "people", "servings": return String(localized: "How many people?")
        case "cuisine": return String(localized: "Cuisine")
        case "city": return String(localized: "City")
        case "location": return String(localized: "Location")
        case "language": return String(localized: "Language")
        case "level": return String(localized: "Level")
        case "goal": return String(localized: "What goal?")
        case "categories": return String(localized: "Categories")
        case "sources": return String(localized: "Sources")
        case "interests": return String(localized: "Interests")
        case "focus": return String(localized: "Focus")
        case "message", "prompt": return String(localized: "Message to send")
        case "timezone", "tz": return String(localized: "Timezone")
        case "senders": return String(localized: "Important senders")
        case "priorities": return String(localized: "Priorities")
        case "gratitude": return String(localized: "What are you grateful for?")
        case "cooking_time", "cook_time": return String(localized: "Cooking time")
        default: return title
        }
    }

    /// The built-in catalog's known field labels in zh-Hans; nil for a label the catalog does not know.
    static func localizedLabel(_ label: String) -> String? {
        switch label {
        case "What time?": return String(localized: "What time?")
        case "Which day?": return String(localized: "Which day?")
        case "What days?": return String(localized: "What days?")
        case "Where to deliver?": return String(localized: "Where to deliver?")
        case "How often?": return String(localized: "How often?")
        case "What exactly to watch?": return String(localized: "What exactly to watch?")
        case "Alert me when…": return String(localized: "Alert me when…")
        case "Repeat on": return String(localized: "Repeat on")
        case "Remind me to…": return String(localized: "Remind me to…")
        case "Which habit?": return String(localized: "Which habit?")
        case "Start hour": return String(localized: "Start hour")
        case "End hour": return String(localized: "End hour")
        case "Learn about…": return String(localized: "Learn about…")
        case "Note", "Notes": return String(localized: "Note")
        case "Topic", "What topic?", "Which topic?": return String(localized: "Topic")
        case "Companies to watch", "Which companies?": return String(localized: "Companies to watch")
        case "Keywords", "What keywords?": return String(localized: "Keywords")
        case "Bills to watch": return String(localized: "Bills to watch")
        case "Diet", "Dietary needs": return String(localized: "Dietary needs")
        case "How many people?": return String(localized: "How many people?")
        case "Cooking time": return String(localized: "Cooking time")
        case "Cuisine": return String(localized: "Cuisine")
        case "City": return String(localized: "City")
        case "Location": return String(localized: "Location")
        case "Language": return String(localized: "Language")
        case "Level": return String(localized: "Level")
        case "Goal", "What goal?": return String(localized: "What goal?")
        case "Categories": return String(localized: "Categories")
        case "Sources": return String(localized: "Sources")
        case "Interests": return String(localized: "Interests")
        case "Focus": return String(localized: "Focus")
        case "Reminder": return String(localized: "Reminder")
        case "Message": return String(localized: "Message to send")
        case "Timezone": return String(localized: "Timezone")
        case "Which inbox?": return String(localized: "Which inbox?")
        case "Important senders": return String(localized: "Important senders")
        case "Priorities": return String(localized: "Priorities")
        case "What are you grateful for?": return String(localized: "What are you grateful for?")
        case "Servings": return String(localized: "Servings")
        default: return nil
        }
    }
}

nonisolated struct Blueprint: Hashable, Sendable, Codable, Identifiable {
    var key: String
    var title: String
    var description: String
    var category: String
    var fields: [BlueprintField]
    /// [v1.0.0] Server-computed default values (`prefill`) from `GET /api/cron/blueprints`.
    var prefill: [String: String]? = nil

    var id: String { key }

    // The gateway owns the template and its fields. Localize the display copy only for its built-in keys.
    var displayTitle: String { localizedCopy?.title ?? title }
    var displayDescription: String { localizedCopy?.description ?? description }

    private var localizedCopy: (title: String, description: String)? {
        guard Bundle.main.preferredLocalizations.first == "zh-Hans" else { return nil }
        return switch key {
        case "morning-brief": (String(localized: "Morning briefing"), String(localized: "A short daily briefing: today's calendar, weather, and anything urgent waiting on you."))
        case "important-mail": (String(localized: "Important-mail monitor"), String(localized: "Check your inbox periodically and ping you ONLY about mail that actually needs attention."))
        case "weekly-review": (String(localized: "Weekly review"), String(localized: "A weekly recap: what got done, what's still open, and what's coming up."))
        case "workday-start": (String(localized: "Workday start reminder"), String(localized: "A weekday nudge with your agenda and top priorities."))
        case "custom-reminder": (String(localized: "Custom reminder"), String(localized: "A recurring reminder in your own words, on your schedule."))
        case "evening-winddown": (String(localized: "Evening wind-down"), String(localized: "An end-of-day check-in: tomorrow's calendar at a glance and anything you should prep tonight."))
        case "news-digest": (String(localized: "Topic news digest"), String(localized: "A recurring digest on a topic you care about — deduped against what was already sent, so only genuinely new items land."))
        case "bill-renewal-watch": (String(localized: "Bills & renewals reminder"), String(localized: "A heads-up before a recurring payment, subscription renewal, or due date — so nothing auto-charges by surprise."))
        case "price-watch": (String(localized: "Price & availability watch"), String(localized: "Watch an exact product, flight, hotel, or listing and alert when your price or availability condition is met."))
        case "competitor-watch": (String(localized: "Competitor news watch"), String(localized: "Track named companies for material news — launches, pricing, funding, filings — with a cited digest."))
        case "habit-checkin": (String(localized: "Habit check-in"), String(localized: "A recurring nudge to keep a habit on track and reflect on whether you did it."))
        case "hydration-move": (String(localized: "Hydration & movement nudge"), String(localized: "A periodic nudge during the day to drink water, stand up, and stretch."))
        case "meal-plan": (String(localized: "Weekly meal plan"), String(localized: "A weekly meal plan plus a consolidated grocery list, tuned to your diet and how much time you have to cook."))
        case "learn-daily": (String(localized: "Daily learning drip"), String(localized: "One bite-sized lesson a day on a topic you want to learn, building progressively over time."))
        case "gratitude-journal": (String(localized: "Gratitude & reflection prompt"), String(localized: "A gentle evening prompt to reflect on the day and note what went well."))
        case "on-this-day": (String(localized: "On-this-day discovery"), String(localized: "A daily dose of curiosity: a notable historical event, fact, or word for the day."))
        default: nil
        }
    }

    init(key: String, title: String, description: String = "", category: String = "", fields: [BlueprintField] = [],
         prefill: [String: String]? = nil) {
        self.key = key; self.title = title; self.description = description; self.category = category; self.fields = fields
        self.prefill = prefill
    }

    /// Lenient: a missing `fields` is an empty list, a wrong-typed entry is dropped, never fatal.
    init?(json: JSONValue) {
        guard case .object = json, let key = json["key"]?.pgString?.pgTrim, !key.isEmpty else { return nil }
        self.key = key
        let named = json["title"]?.pgString?.pgTrim ?? ""
        title = named.isEmpty ? JobWords.titleCase(key) : named
        description = json["description"]?.pgString?.pgTrim ?? ""
        category = json["category"]?.pgString ?? ""
        var seen = Set<String>()
        fields = (json["fields"]?.array ?? []).compactMap(BlueprintField.init(json:)).filter { seen.insert($0.name).inserted }
        if let rawPrefill = json["prefill"]?.object {
            var map: [String: String] = [:]
            for (k, v) in rawPrefill {
                if let s = v.pgString { map[k] = s }
            }
            prefill = map.isEmpty ? nil : map
        }
    }

    static func list(_ json: JSONValue) -> [Blueprint] {
        var seen = Set<String>()
        return (json["blueprints"]?.array ?? json.array ?? []).compactMap(Blueprint.init(json:)).filter { seen.insert($0.key).inserted }
    }
}

nonisolated enum JobBlueprints {
    static let deliverField = "deliver"

    /// How a field is asked.
    enum Control: Equatable, Sendable { case time, choice, deliver, text }

    static func control(_ field: BlueprintField) -> Control {
        if field.name == deliverField { return .deliver }
        switch field.type {
        case "time": return .time
        // A choice field the catalog gave no choices is asked as text (never an empty menu).
        case "enum", "weekdays": return field.options.isEmpty ? .text : .choice
        default: return .text
        }
    }

    private static let exampleDefault = RX(#"^(?:an?|two or three|one or two|some)\s.*(?:\sor\s|,)"#, .caseInsensitive)

    /// A text default that describes what to type ("a product URL or exact flight/hotel/listing description").
    static func isExampleDefault(_ field: BlueprintField) -> Bool {
        field.type == "text" && exampleDefault.test((field.defaultValue ?? "").pgTrim)
    }

    /// The form's first values: server `prefill` (v1.0.0) when supplied, else each field's default — except the deliver
    /// slot's '' or 'origin' (the phone is not a chat a job can come from) → 'local', and an example default → ''.
    static func initialValues(_ blueprint: Blueprint) -> [String: String] {
        var out: [String: String] = [:]
        for field in blueprint.fields {
            if let prefilled = blueprint.prefill?[field.name] {
                if field.name == deliverField && (prefilled.isEmpty || prefilled == "origin") { out[field.name] = "local" }
                else { out[field.name] = prefilled }
                continue
            }
            let seeded = field.defaultValue ?? ""
            if field.name == deliverField && (seeded.isEmpty || seeded == "origin") { out[field.name] = "local" }
            else if isExampleDefault(field) { out[field.name] = "" }
            else { out[field.name] = seeded }
        }
        return out
    }

    private static var weekdayWords: [String: String] {
        ["everyday": String(localized: "Every day"), "weekdays": String(localized: "Weekdays"), "weekends": String(localized: "Weekends")]
    }

    /// A choice in words: "everyday" → "Every day", "sunday" → "Sunday", a start hour "7" → "7 AM", minutes between
    /// checks "30" → "Every 30 minutes"; anything else keeps its words with a capital.
    static func optionLabel(_ field: BlueprintField, _ option: String) -> String {
        let value = option.pgTrim
        if let words = weekdayWords[value] { return words }
        if let day = JobWords.days.firstIndex(where: { $0.lowercased() == value.lowercased() }) { return JobWords.displayWeekday(day) }
        if let n = JobWords.int(value) {
            if field.name.hasSuffix("_hour") && n <= 23 { return n < 12 ? String(localized: "\(n % 12 == 0 ? 12 : n % 12) AM") : String(localized: "\(n % 12 == 0 ? 12 : n % 12) PM") }
            if RX.c(#"^interval_(?:min|minutes)$"#).test(field.name) { return n == 60 ? String(localized: "Every hour") : String(localized: "Every \(n) minutes") }
            if RX.c(#"^interval_(?:h|hours)$"#).test(field.name) { return n == 1 ? String(localized: "Every hour") : (n == 24 ? String(localized: "Once a day") : String(localized: "Every \(n) hours")) }
            return value
        }
        if Bundle.main.preferredLocalizations.first == "zh-Hans", let words = Self.localizedOption(value.lowercased()) {
            return words
        }
        return value.prefix(1).uppercased() + value.dropFirst()
    }

    /// A word option the built-in catalog is known to offer, in zh-Hans; nil keeps the server's word.
    private static func localizedOption(_ value: String) -> String? {
        switch value {
        case "daily": return String(localized: "Daily")
        case "weekly": return String(localized: "Weekly")
        case "monthly": return String(localized: "Monthly")
        case "hourly": return String(localized: "Hourly")
        case "morning": return String(localized: "Morning")
        case "afternoon": return String(localized: "Afternoon")
        case "evening": return String(localized: "Evening")
        case "night": return String(localized: "Night")
        case "noon": return String(localized: "Noon")
        case "midnight": return String(localized: "Midnight")
        case "yes", "true": return String(localized: "Yes")
        case "no", "false": return String(localized: "No")
        case "on": return String(localized: "On")
        case "off": return String(localized: "Off")
        case "all": return String(localized: "All")
        case "none": return String(localized: "None")
        case "brief": return String(localized: "Brief")
        case "detailed": return String(localized: "Detailed")
        case "friendly": return String(localized: "Friendly")
        case "formal": return String(localized: "Formal")
        case "casual": return String(localized: "Casual")
        case "beginner": return String(localized: "Beginner")
        case "intermediate": return String(localized: "Intermediate")
        case "advanced": return String(localized: "Advanced")
        case "vegetarian": return String(localized: "Vegetarian")
        case "vegan": return String(localized: "Vegan")
        case "origin": return String(localized: "Where it was created")
        case "local": return String(localized: "Run History Only")
        case "inbox": return String(localized: "Inbox")
        case "email": return String(localized: "Email")
        default: return nil
        }
    }

    private static func capitalised(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// The hint under a field: a time follows the gateway computer's clock; "(24h)" is dropped; nothing for text
    /// fields (their hint is the placeholder) or the deliver slot (its rows explain themselves).
    static func fieldHelp(_ field: BlueprintField) -> String? {
        if field.name == deliverField { return nil }
        if field.type == "time" { return JobSchedule.clockNote }
        if control(field) == .text { return nil }
        let text = RX.c(#"\s*\(24h\)"#, .caseInsensitive).replace(field.help, with: "").pgTrim
        if let known = localizedHelp(text) { return known }
        return text.isEmpty ? nil : capitalised(text)
    }

    /// The built-in catalog's known field help in zh-Hans (matched case-insensitively, "(24h)" aside);
    /// nil for help the catalog does not know, which keeps the server's words.
    private static func localizedHelp(_ help: String) -> String? {
        guard Bundle.main.preferredLocalizations.first == "zh-Hans" else { return nil }
        let text = RX.c(#"\s*\(24h\)"#, .caseInsensitive).replace(help, with: "").pgTrim.lowercased()
        switch text {
        case "hours between checks — be gentle with rate limits":
            return String(localized: "Hours between checks — be gentle with rate limits")
        case "minutes between checks — be gentle with rate limits", "minutes between checks":
            return String(localized: "Minutes between checks")
        case "hours between nudges":
            return String(localized: "Hours between nudges")
        case "first hour of the active window":
            return String(localized: "First hour of the active window")
        case "last hour of the active window":
            return String(localized: "Last hour of the active window")
        case "url or precise description — variant, dates, seller":
            return String(localized: "URL or precise description — variant, dates, seller")
        case "threshold price (state the currency), availability, or terms change":
            return String(localized: "Threshold price (state the currency), availability, or terms change")
        case "24h local time, e.g. 08:00", "local time, e.g. 08:00":
            return String(localized: "24h local time, e.g. 08:00")
        default: return nil
        }
    }

    /// A text field's placeholder: its help, else its label.
    static func placeholder(_ field: BlueprintField) -> String {
        let help = field.help.pgTrim
        if let known = localizedHelp(help) { return known }
        return help.isEmpty ? field.displayTitle : capitalised(help)
    }

    /// "422: missing required value: time (What time?)" → "missing required value: time (What time?)".
    /// In zh-Hans the gateway's known refusal shapes are said in Chinese (the field name stays, so
    /// `fieldNamed` can still find the field); anything else keeps the server's words.
    static func cleanFieldError(_ message: String) -> String {
        let text = RX.c(#"^\d+:\s*"#).replace(message, with: "", all: false)
        guard Bundle.main.preferredLocalizations.first == "zh-Hans" else { return text }
        if let hit = RX.c(#"^missing required value:\s*([\w-]+)\s*\((.*)\)$"#).exec(text), let name = hit[1] {
            let label = hit[2].flatMap { BlueprintField.localizedLabel($0) } ?? hit[2] ?? name
            return String(localized: "Missing required value: \(name) (\(label))")
        }
        if let hit = RX.c(#"^invalid time\s+'([^']*)'"#, .caseInsensitive).exec(text), let value = hit[1] {
            return String(localized: "Invalid time '\(value)' — use HH:MM (24h)")
        }
        if RX.c(#"^a time is required"#, .caseInsensitive).test(text) {
            return String(localized: "A time is required.")
        }
        if let hit = RX.c(#"^unknown recurrence\s+'([^']*)'\s*—\s*one of\s+(.+)$"#, .caseInsensitive).exec(text),
           let value = hit[1], let options = hit[2] {
            return String(localized: "Unknown recurrence '\(value)' — one of \(options)")
        }
        if let hit = RX.c(#"^unknown day\s+'([^']*)'"#, .caseInsensitive).exec(text), let value = hit[1] {
            return String(localized: "Unknown day '\(value)'")
        }
        if let hit = RX.c(#"^([\w-]+)='([^']*)' not allowed\s*—\s*one of\s+(.+)$"#).exec(text),
           let name = hit[1], let value = hit[2], let options = hit[3] {
            return String(localized: "\(name)='\(value)' is not allowed — choose one of: \(options)")
        }
        if let hit = RX.c(#"^unknown slots?:\s*(.+?)\s*—\s*valid:\s*(.+)$"#, .caseInsensitive).exec(text),
           let slots = hit[1], let valid = hit[2] {
            return String(localized: "Unknown field(s): \(slots) — valid: \(valid)")
        }
        if let hit = RX.c(#"^unknown blueprint:\s*(.+)$"#, .caseInsensitive).exec(text), let key = hit[1] {
            return String(localized: "Unknown blueprint: \(key)")
        }
        if let hit = RX.c(#"^invalid schedule:?\s*(.+)$"#, .caseInsensitive).exec(text), let value = hit[1] {
            return String(localized: "Invalid schedule: \(value)")
        }
        return text
    }

    /// The field a gateway refusal names ("missing required value: time (", "interval_h='9' not allowed", "invalid time").
    static func fieldNamed(in error: String, of blueprint: Blueprint) -> String? {
        let names = blueprint.fields.map(\.name)
        if let hit = RX.c(#"missing required value:\s*([\w-]+)"#).exec(error)?[1], names.contains(hit) { return hit }
        if let hit = RX.c(#"缺少必填项：([\w-]+)"#).exec(error)?[1], names.contains(hit) { return hit }
        if let hit = RX.c(#"^([\w-]+)="#).exec(error)?[1], names.contains(hit) { return hit }
        if RX.c(#"invalid time|a time is required|时间.*无效|需要填写时间"#, .caseInsensitive).test(error) { return blueprint.fields.first { $0.type == "time" }?.name }
        if RX.c(#"unknown recurrence|未知的重复方式"#, .caseInsensitive).test(error), names.contains("recurrence") { return "recurrence" }
        if RX.c(#"unknown day|未知的星期"#, .caseInsensitive).test(error), names.contains("day") { return "day" }
        return nil
    }

    /// "08:15" ↔ hour and minute. nil for anything that is not a 24 h time.
    static func time(_ value: String) -> (hour: Int, minute: Int)? {
        guard let match = RX.c(#"^(\d{1,2}):(\d{2})"#).exec(value.pgTrim), let hour = Int(match[1] ?? ""), let minute = Int(match[2] ?? ""),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return (hour, minute)
    }

    static func timeValue(hour: Int, minute: Int) -> String { String(format: "%02d:%02d", hour, minute) }

    /// A non-optional field is still blank (Create waits).
    static func isIncomplete(_ blueprint: Blueprint, _ values: [String: String]) -> Bool {
        blueprint.fields.contains { !$0.optional && (values[$0.name] ?? "").pgTrim.isEmpty }
    }

    /// Title and description contain the words (the Blueprints section follows the Jobs search).
    static func matches(_ blueprint: Blueprint, _ words: String) -> Bool {
        words.isEmpty || blueprint.title.lowercased().contains(words) || blueprint.description.lowercased().contains(words)
            || blueprint.displayTitle.lowercased().contains(words) || blueprint.displayDescription.lowercased().contains(words)
    }
}
