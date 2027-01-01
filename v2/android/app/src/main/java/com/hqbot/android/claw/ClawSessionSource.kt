package com.hqbot.android.claw

import org.json.JSONObject

enum class ClawZone { SIDE, MESSAGES, GROUPS, CODING }

// Only known services get a destination label. An arbitrary provider string or peer ID isn't a label.
private val services = mapOf(
    "telegram" to "Telegram", "discord" to "Discord", "slack" to "Slack", "whatsapp" to "WhatsApp",
    "signal" to "Signal", "matrix" to "Matrix", "mattermost" to "Mattermost", "sms" to "SMS",
    "imessage" to "iMessage", "bluebubbles" to "iMessage", "googlechat" to "Google Chat",
    "teams" to "Microsoft Teams", "msteams" to "Microsoft Teams", "nostr" to "Nostr",
    "homeassistant" to "Home Assistant", "photon" to "Photon", "email" to "Email",
    "webhook" to "Webhook", "api_server" to "API", "weixin" to "WeChat", "wechat" to "WeChat",
    "wecom" to "WeCom", "qqbot" to "QQ", "yuanbao" to "Yuanbao", "dingtalk" to "DingTalk", "feishu" to "Feishu",
)

internal fun clawService(source: String) = services[source.trim().lowercase()]

internal fun JSONObject.sessionChannel(key: String): String {
    val explicit = label("channel", "lastChannel").ifEmpty { optJSONObject("origin").label("provider") }
        .ifEmpty { optJSONObject("deliveryContext").label("channel") }.lowercase()
    if (explicit.isNotEmpty()) return explicit
    val parts = key.lowercase().split(':', limit = 5)
    if (parts.size == 5 && parts[3] in setOf("direct", "dm", "group", "room", "channel") && parts[2] in services)
        return parts[2]
    return label("source").lowercase().takeIf { it in services }.orEmpty()
}

internal fun JSONObject.sessionZone(key: String, source: String): ClawZone {
    val kind = label("kind").lowercase()
    val low = key.lowercase()
    val tree = optJSONObject("worktree")
    val parts = low.split(':', limit = 5)
    return when {
        kind in setOf("coding", "acp", "cli") || ":acp:" in low || ":codex:" in low || ":claude:" in low ||
            label("worktreePath", "execNode", "harness").isNotEmpty() || tree.label("path", "branch").isNotEmpty() ->
            ClawZone.CODING
        kind in setOf("group", "room", "channel") || ":group:" in low || ":room:" in low ||
            parts.getOrNull(3) == "channel" || label("room").isNotEmpty() -> ClawZone.GROUPS
        source in services || (parts.size == 5 && parts[3] in setOf("direct", "dm") &&
            parts[2] !in setOf("", "webchat", "ui", "gateway", "cli", "main", "desktop", "tui")) -> ClawZone.MESSAGES
        else -> ClawZone.SIDE
    }
}

private val peerSuffix = Regex("""\s+id:\S+\s*$""")
private val handleSuffix = Regex("""\s*\(@[^)]*\)\s*$""")

internal fun JSONObject.personName(): String {
    val name = label("customName", "label", "displayName").ifEmpty { optJSONObject("origin").label("label", "name") }
        .ifEmpty { label("peerName", "senderName") }.take(256)
    return name.replace(peerSuffix, "").replace(handleSuffix, "").trim().ifBlank { name }
}

internal fun String.sessionDetail(): String = takeIf { it.length <= 256 && it.none { ch ->
    ch.isISOControl() || ch in '\u202a'..'\u202e' || ch in '\u2066'..'\u2069'
} }.orEmpty()

internal fun JSONObject.sessionRepo(): String {
    val tree = optJSONObject("worktree")
    val path = label("repoName").ifEmpty { tree.label("repo") }.ifEmpty { label("worktreePath") }
        .ifEmpty { tree.label("path") }.ifEmpty { label("cwd", "workspace") }
    return path.trimEnd('/', '\\').substringAfterLast('/').substringAfterLast('\\').sessionDetail()
}
