// DEBUG-only production-shaped catalog replay. All model names are stand-ins.
#if DEBUG
import Foundation

enum UsageCatalogDemo {
    nonisolated static var enabled: Bool { UserDefaults.standard.string(forKey: "HQDemoUsage") == "production" }

    nonisolated static func catalog(cachedQuota: Bool = false) -> ModelOptions {
        ModelOptions(json: payload(cachedQuota: cachedQuota))
    }

    nonisolated static func payload(cachedQuota: Bool = false) -> JSONValue {
        var key: [String: JSONValue] = ["slug": "openrouter", "name": "OpenRouter", "authenticated": true,
                                       "models": .array((1...46).map { .string("example-key-\($0)") })]
        if cachedQuota { key["usage"] = ["windows": [["label": "API key quota", "used_percent": 100]]] }
        return ["providers": [
            ["slug": "nous", "name": "Nous", "authenticated": true, "models": ["example-model"],
             "plan_usage": ["gauges": [["label": "week", "left_fraction": 0.75]]]],
            .object(key),
            ["slug": "anthropic", "name": "Anthropic", "authenticated": true,
             "models": .array((1...17).map { .string("example-oauth-\($0)") }),
             "usage": ["accounts": [
                ["id": "fp:e3b18ea224528f94", "label": "anthropic-oauth-1", "windows": [], "state": "unknown", "resets_at": .null],
                ["id": "fp:ce80c92f8355456d", "label": "claude_code", "windows": [], "state": "unknown", "resets_at": .null]
             ]]],
            ["slug": "openai-codex", "name": "Codex", "authenticated": true, "models": ["example-model"],
             "usage": ["windows": [["label": "Weekly", "used_percent": 68]]]],
            ["slug": "xai-oauth", "name": "Grok", "authenticated": true, "models": ["example-model"]],
            ["slug": "typesafe", "name": "Typesafe", "authenticated": true, "models": ["example-model"]]
        ]]
    }
}
#endif
