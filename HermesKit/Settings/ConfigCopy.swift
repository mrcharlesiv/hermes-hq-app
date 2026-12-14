// Field labels, descriptions and choice lists for the gateway's config keys, as the web app words them
// (`vendor/.../app/settings/constants.ts` FIELD_LABELS, FIELD_DESCRIPTIONS, ENUM_OPTIONS, FREE_INPUT_KEYS, plus the
// phone's own rows: `display.resume_last_session` from appearance-settings.tsx and `agent.tool_use_enforcement`'s words
// from settings-ios-list.tsx). A key with no copy here reads as its last path part, title-cased.

import Foundation

nonisolated enum ConfigCopy {
    static let reasoningEfforts = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]

    /// Number keys whose 0 means "work it out" (their rows read "Automatic").
    static let zeroMeansAutomatic: Set<String> = ["model_context_length"]

    static var labels: [String: String] { [
        "model": String(localized: "Default Model"),
        "model_context_length": String(localized: "Context Window"),   // [context-window] its own page now (Hermes' desktop app's name)
        "fallback_providers": String(localized: "Fallback Models"),
        "toolsets": String(localized: "Tool Groups Bots Can Use"),   // Stress test 2026-10-28 #100 (both): plain words, keys unchanged
        "timezone": String(localized: "Time Zone"),
        "display.personality": String(localized: "Personality"),
        "display.show_reasoning": String(localized: "Reasoning Blocks"),
        "display.resume_last_session": String(localized: "Reopen Last Chat on Launch"),
        "desktop.repo_scan_enabled": String(localized: "Automatic Repository Discovery"),
        "desktop.repo_scan_roots": String(localized: "Repository Discovery Roots"),
        "desktop.repo_scan_exclude_paths": String(localized: "Excluded Repository Paths"),
        "agent.max_turns": String(localized: "Max Agent Steps"),
        "agent.image_input_mode": String(localized: "Image Attachments"),
        "agent.api_max_retries": String(localized: "API Retries"),
        "agent.service_tier": String(localized: "Fast Mode"),   // Mac polish #133: Main Model's switch's name, for the same setting
        "agent.tool_use_enforcement": String(localized: "Make Models Use Tools"),
        "agent.reasoning_effort": String(localized: "Reasoning Effort"),
        "terminal.cwd": String(localized: "Working Directory"),
        "terminal.backend": String(localized: "Execution Backend"),
        "terminal.timeout": String(localized: "Command Timeout"),
        "terminal.persistent_shell": String(localized: "Persistent Shell"),
        "terminal.env_passthrough": String(localized: "Variables Passed to Commands"),
        "terminal.docker_image": String(localized: "Docker Image"),
        "terminal.singularity_image": String(localized: "Singularity Image"),
        "terminal.modal_image": String(localized: "Modal Image"),
        "terminal.daytona_image": String(localized: "Daytona Image"),
        "file_read_max_chars": String(localized: "File Read Limit"),
        "tool_output.max_bytes": String(localized: "Terminal Output Limit"),
        "tool_output.max_lines": String(localized: "File Page Limit"),
        "tool_output.max_line_length": String(localized: "Line Length Limit"),
        "code_execution.mode": String(localized: "Code Execution Mode"),
        "approvals.mode": String(localized: "Approval Mode"),
        "approvals.timeout": String(localized: "Approval Timeout"),
        "agent.clarify_timeout": String(localized: "Question Timeout"),   // a tester lost an interview's answers to the 90 s default
        "approvals.mcp_reload_confirm": String(localized: "Ask Before Reloading Connectors"),   // Stress test 2026-10-28 #100, round 2 (both)
        "command_allowlist": String(localized: "Command Allowlist"),
        "security.redact_secrets": String(localized: "Redact Secrets"),
        "security.allow_private_urls": String(localized: "Web Tools Open Private Addresses"),   // #105 (both): told apart from the browser's two
        "browser.allow_private_urls": String(localized: "Browser Opens Private Addresses"),
        "browser.auto_local_for_private_urls": String(localized: "Use the Local Browser for Private Addresses"),
        "browser.use_real_profile": String(localized: "Use My Real Browser Profile"),
        "checkpoints.enabled": String(localized: "File Checkpoints"),
        "checkpoints.max_snapshots": String(localized: "Checkpoint Limit"),
        "memory.memory_enabled": String(localized: "Save Memories"),   // #105 (both): not the page's own name
        "memory.user_profile_enabled": String(localized: "User Profile"),
        "memory.memory_char_limit": String(localized: "Memory Budget"),
        "memory.user_char_limit": String(localized: "Profile Budget"),
        "memory.provider": String(localized: "Memory Provider"),
        "context.engine": String(localized: "Context Engine"),
        "compression.enabled": String(localized: "Auto-Compression"),
        "compression.threshold": String(localized: "Compression Threshold"),
        "compression.codex_gpt55_autoraise": String(localized: "Compress Later for ChatGPT Sign-In"),
        "compression.target_ratio": String(localized: "Compression Target"),
        "compression.protect_last_n": String(localized: "Protected Recent Messages"),
        "auxiliary.compression.timeout": String(localized: "Compression Model Timeout (s)"),
        "delegation.model": String(localized: "Subagent Model"),
        "delegation.provider": String(localized: "Subagent Provider"),
        "delegation.max_iterations": String(localized: "Subagent Turn Limit"),
        "delegation.max_concurrent_children": String(localized: "Parallel Subagents"),
        "delegation.child_timeout_seconds": String(localized: "Subagent Timeout"),
        "delegation.reasoning_effort": String(localized: "Subagent Reasoning Effort"),
    ].merging(VoiceSettingsCatalog.labels) { own, _ in own } }   // [talk] Settings › Voice

    /// Mac polish #132: what a list holds, for its count ("3 toolsets", "1 command"; it said "3 Items"). A list not
    /// named here counts "items".
    static var listNouns: [String: (one: String, many: String)] { [
        "toolsets": (String(localized: "toolset"), String(localized: "toolsets")),
        "command_allowlist": (String(localized: "command"), String(localized: "commands")),
        "terminal.env_passthrough": (String(localized: "variable"), String(localized: "variables")),
        "desktop.repo_scan_roots": (String(localized: "folder"), String(localized: "folders")),
        "desktop.repo_scan_exclude_paths": (String(localized: "folder"), String(localized: "folders")),
        "fallback_providers": (String(localized: "model"), String(localized: "models")),
    ] }

    static var descriptions: [String: String] { [
        "model": String(localized: "Used for new chats unless you pick a different model in the chat."),
        "model_context_length": String(localized: "Overrides the detected context window of the main chat model only. Automatic uses the selected model’s own. Doesn’t affect auxiliary or Mixture of Agents models."),
        "fallback_providers": String(localized: "Backup models to try, in order, if the default model fails."),
        "display.personality": String(localized: "Default assistant style for new chats."),   // Mac polish #132: chats, not sessions
        "display.show_reasoning": String(localized: "Show reasoning sections when the model provides them."),
        "display.resume_last_session": String(localized: "When on, HQ reopens your most recent chat when it starts. Turn it off to always start on the Bots list."),
        "desktop.repo_scan_enabled": String(localized: "Scan folders on \(HostWord.localizedPhrase) for Git repositories to show in Projects."),
        "desktop.repo_scan_roots": String(localized: "Folders to scan. Leave empty to scan the home folder."),
        "desktop.repo_scan_exclude_paths": String(localized: "Folders (and everything in them) to skip during repository discovery."),
        // Mac polish #132: its list's own choice, not "Leave it blank".
        "timezone": String(localized: "The time zone Hermes works in. Choose System Default to use the time zone of \(HostWord.localizedPhrase)."),
        "browser.use_real_profile": String(localized: "Local browsing uses your real logins. Hermes copies your default browser’s profile (cookies, logins, preferences) into a managed snapshot and drives it with its own Chromium; your live profile is never opened directly. Only Chromium browsers (Chrome, Edge, Brave, Chromium) are supported. Off by default."),
        "agent.image_input_mode": String(localized: "How image attachments are sent to the model."),
        "agent.max_turns": String(localized: "The most tool-calling steps Hermes takes before it stops a run."),
        "agent.reasoning_effort": String(localized: "How hard the model thinks before it answers, for models that support it."),
        "terminal.cwd": String(localized: "Default project folder for tool and terminal work."),
        "terminal.persistent_shell": String(localized: "Keep shell state between commands when the backend supports it."),
        "terminal.env_passthrough": String(localized: "Names of environment variables that commands and tools can read."),
        "terminal.docker_image": String(localized: "Container image used when the execution backend is Docker."),
        "terminal.singularity_image": String(localized: "Image used when the execution backend is Singularity."),
        "terminal.modal_image": String(localized: "Image used when the execution backend is Modal."),
        "terminal.daytona_image": String(localized: "Image used when the execution backend is Daytona."),
        "code_execution.mode": String(localized: "How strictly code execution is scoped to the current project."),
        "file_read_max_chars": String(localized: "The most characters Hermes reads from a file in one request."),
        "approvals.mode": String(localized: "How Hermes handles commands that need your approval."),
        "approvals.timeout": String(localized: "How long approval prompts wait before timing out."),
        "agent.clarify_timeout": String(localized: "How long the bot waits for your answers to its questions before it moves on. 0 waits until you answer."),
        "security.redact_secrets": String(localized: "Hide detected secrets from what the model sees, when possible."),
        "checkpoints.enabled": String(localized: "Create rollback snapshots before file edits."),
        "memory.memory_enabled": String(localized: "Save lasting memories that can help future chats."),
        "memory.user_profile_enabled": String(localized: "Keep a compact profile of your preferences."),
        "context.engine": String(localized: "How Hermes manages long conversations near the context limit."),
        "compression.enabled": String(localized: "Summarize older context when conversations get large."),
        "compression.codex_gpt55_autoraise": String(localized: "For models you use through a ChatGPT sign-in that allow it, wait until a chat is 85% full before summarizing it."),
        "auxiliary.compression.timeout": String(localized: "How long to wait for the compression model on each call. Raise it for slow local models."),
        // Stress test 2026-10-28 #100 (both): the gateway's own words named files and values ("MEMORY.md",
        // "normal or fast", "(blank: the main model)"); these say the same in plain words.
        "agent.service_tier": String(localized: "Answers sooner on providers that offer it, and may cost more."),   // Mac polish #133: the choices read Off and On now, not Fast
        "agent.tool_use_enforcement": String(localized: "Push models to call tools instead of describing what they would do."),
        "memory.memory_char_limit": String(localized: "How much Hermes’s saved memories can hold."),
        "memory.user_char_limit": String(localized: "How much your profile can hold."),
        // Round 2 (#59, #100): the unit and default are the field's own (ConfigUnits), so the help doesn't repeat
        // them; "Enabled toolsets." and "Seconds before a command is stopped." were the gateway's words.
        "toolsets": String(localized: "Groups of tools, like web search, files and the terminal, that bots can use."),
        "terminal.timeout": String(localized: "How long a command can run before it is stopped."),
        "delegation.model": String(localized: "Leave blank to use the main model."),
        "delegation.provider": String(localized: "Leave blank to use the main model’s provider."),
        "delegation.max_iterations": String(localized: "Maximum tool-calling turns each subagent can take before stopping."),
        "delegation.max_concurrent_children": String(localized: "How many subagents can run at the same time."),
        "delegation.child_timeout_seconds": String(localized: "How long a subagent can run before it is stopped."),
        "delegation.reasoning_effort": String(localized: "How hard subagents think before answering, when a model route doesn’t override it."),
        // #105 (both): three look-alike switches on two pages; each says which one it is.
        "security.allow_private_urls": String(localized: "Lets web tools reach addresses on your own network, like localhost. The browser has its own switch under Browser › Local & Private URLs."),
        "browser.allow_private_urls": String(localized: "Lets the browser open addresses on your own network, like localhost. Web tools have their own switch under Safety › Privacy & Network."),
        "browser.auto_local_for_private_urls": String(localized: "Open private addresses with the browser on \(HostWord.localizedPhrase)."),
    ].merging(VoiceSettingsCatalog.descriptions) { own, _ in own } }   // [talk]

    static let enumOptions: [String: [String]] = [
        "agent.image_input_mode": ["auto", "native", "text"],
        "agent.service_tier": ["normal", "fast"],   // #100: a choice, not a box reading "normal"; any other value is kept
        "agent.reasoning_effort": reasoningEfforts,
        "approvals.mode": ["manual", "smart", "off"],
        "code_execution.mode": ["project", "strict"],
        "context.engine": ["compressor", "default", "custom"],
        "delegation.reasoning_effort": [""] + reasoningEfforts,
        "terminal.backend": ["local", "docker", "singularity", "modal", "daytona", "ssh"],
    ].merging(VoiceSettingsCatalog.enumOptions) { own, _ in own }   // [talk]

    /// Open-world names: the list is suggestions, a typed value is kept.
    static let freeInputKeys: Set<String> = Set([
        "tts.edge.voice", "voice.gpt_live.voice", "tts.openai.model", "tts.openai.voice", "tts.elevenlabs.voice_id",
        "tts.elevenlabs.model_id", "stt.openai.model",
    ]).union(VoiceSettingsCatalog.freeInputKeys)   // [talk]

    static var optionLabels: [String: [String: String]] { [
        "agent.tool_use_enforcement": ["auto": String(localized: "Auto (Recommended)"), "true": String(localized: "Every Model"), "false": String(localized: "Never")],
        "agent.reasoning_effort": ["none": String(localized: "Off"), "xhigh": String(localized: "Extra High")],
        "delegation.reasoning_effort": ["none": String(localized: "Off"), "xhigh": String(localized: "Extra High")],
        "terminal.backend": ["ssh": "SSH"],
        "agent.service_tier": ["normal": String(localized: "Off"), "fast": String(localized: "On")],   // Mac polish #133: as Main Model's Fast Mode switch reads
    ].merging(VoiceSettingsCatalog.optionLabels) { own, _ in own } }   // [talk]

    // MARK: Gateway-side groups

    /// `display.resume_last_session`'s default: on unless the record says false.
    static func resumeLastSession(_ config: JSONValue?) -> Bool {
        config.flatMap { ConfigPath.get($0, "display.resume_last_session") }?.bool != false
    }

    /// `agent.service_tier` values that mean Fast (`isFastTier`).
    static func isFastTier(_ value: JSONValue?) -> Bool {
        ["fast", "priority", "on", "ultrafast"].contains(ConfigText.text(value).trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// `agent.reasoning_effort` as its picker shows it (`false`/`disabled` read as Off; unset as Medium).
    static func reasoningEffort(_ value: JSONValue?) -> String {
        let raw = ConfigText.text(value).trimmingCharacters(in: .whitespaces).lowercased()
        if raw == "false" || raw == "disabled" { return "none" }
        return raw.isEmpty ? "medium" : raw
    }
}
