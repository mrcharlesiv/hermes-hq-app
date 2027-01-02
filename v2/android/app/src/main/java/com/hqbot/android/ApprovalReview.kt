package com.hqbot.android

import org.json.JSONArray
import org.json.JSONObject

internal data class ApprovalJob(val index: Int, val name: String, val summary: String)

internal data class ApprovalReview(
    val title: String,
    val details: String,
    val jobs: List<ApprovalJob>,
    val complete: Boolean,
    val sandboxAccess: Boolean,
)

// Only the public, decision-bearing fields belong in the review. Context in
// Question keeps their original values, including anything cut off here.
internal fun JSONObject.approvalReview(): ApprovalReview {
    val directKind = text("kind").takeUnless { it == "approval" }.orEmpty()
    val type = text("approval_kind").ifEmpty { directKind }
    val schedule = type == "schedule" || type == "schedule_edit"
    val sandbox = type == "access" || type == "network"
    var complete = (directKind.isEmpty() || type == directKind) &&
        type in setOf("", "command", "access", "network", "schedule", "schedule_edit", "spend")
    var space = 48_000
    fun bounded(raw: String, limit: Int = 4_000): String {
        val length = minOf(space, limit, raw.length)
        space -= length
        val visible = raw.take(length).replace("\r\n", "\n")
        val clean = visible.filterNot { it.category == CharCategory.FORMAT ||
            it.isISOControl() && it != '\n' && it != '\t' }
        if (clean != visible) complete = false
        if (length == raw.length) return clean
        complete = false
        return clean.trimEnd() + "…"
    }
    fun JSONObject.field(key: String, limit: Int = 4_000): String {
        if (isNull(key)) return ""
        val raw = opt(key)
        if (raw !is String) { complete = false; return "" }
        return bounded(raw, limit).let { if (key == "diff" || key == "command") it else it.trim() }
    }
    val title = field("title", 240)
    val command = field("command", 8_000)
    val description = field("description")
    val path = field("path")
    val host = field("host")
    val label = field("label")
    val heading = title.ifEmpty {
        when (type) {
            "schedule" -> "Schedule jobs?"
            "schedule_edit" -> "Change a scheduled job?"
            "spend" -> "Approve a paid job?"
            else -> listOf(command, path, host, label, description).firstOrNull { it.isNotBlank() }.orEmpty()
        }
    }
    val lines = mutableListOf<String>()
    fun line(name: String, content: String) {
        if (content.isNotEmpty()) lines += if (name.isEmpty()) content else "$name: $content"
    }
    if (command != heading) line("Command", command)
    if (label != heading) line("", label)
    if (description != heading) line("", description)
    if (path != heading) line("Path", path)
    if (host != heading) line("Host", host)
    val access = field("access")
    if (type == "access" && (path.isEmpty() || access !in setOf("", "read", "read_write")) ||
        type == "network" && host.isEmpty()) complete = false
    line("Access", when (access) {
        "read" -> "Read only"
        "read_write" -> "Read and write"
        else -> access
    })
    // On sandbox prompts Hermes' wire choice "once" covers the whole sandbox lifetime.
    if (sandbox && complete) lines += "Access lasts until the sandbox is turned off."
    line("Risk", field("risk"))
    line("Working folder", field("cwd"))
    line(if (lines.isEmpty()) "" else "Reason", field("reason"))
    field("why").takeUnless { it in description }?.let { line("Why", it) }
    line("Runs on", field("runs_on"))
    val jobs = mutableListOf<ApprovalJob>()
    val rawJobs = optJSONArray("jobs")
    if (!isNull("jobs") && (rawJobs == null || !schedule || rawJobs.length() !in 1..200)) {
        complete = false
    } else if (rawJobs != null) {
        val seen = mutableSetOf<Int>()
        for (n in 0 until rawJobs.length()) {
            val item = rawJobs.optJSONObject(n)
            val index = item?.opt("index") as? Number
            val name = item?.field("name", 400).orEmpty()
            val summary = item?.field("summary", 2_000).orEmpty()
            if (index == null || index.toInt() < 1 || index.toDouble() != index.toInt().toDouble() ||
                !seen.add(index.toInt()) || name.isBlank() && summary.isBlank()) {
                complete = false
            } else jobs += ApprovalJob(index.toInt(), name, summary)
        }
    }
    if (schedule || type == "spend") {
        if (jobs.isEmpty() && description.isEmpty()) complete = false
    } else if (listOf(command, path, host, description, label).all { it.isBlank() }) complete = false

    if (!isNull("effect")) {
        val effect = child("effect")
        val action = when (effect.field("action")) {
            "send" -> "Sends to"
            "draft" -> "Draft for"
            "delete" -> "Deletes in"
            else -> { complete = false; "Unknown effect" }
        }
        val recipients = effect.namesOf("recipients")
        if (recipients.isEmpty() || recipients.size != effect.optJSONArray("recipients")?.length() ||
            recipients.any { it.isBlank() }) complete = false
        line(action, bounded(recipients.joinToString()).ifBlank { "Recipients unavailable" })
        line("Account", effect.field("account").ifBlank { "Signed-in account unknown" })
        line("Can be undone", when (effect.opt("reversible")) {
            true -> "Yes"
            false -> "No"
            else -> "Unknown"
        })
        val unreadable = effect.optJSONArray("unreadable")
        if (!effect.isNull("unreadable") && unreadable?.length() != 0) {
            complete = false
            line("Couldn’t read", bounded(effect.namesOf("unreadable").joinToString()))
        }
    }
    if (!isNull("file_diff")) {
        val file = child("file_diff")
        val filename = file.field("path")
        val diff = file.field("diff", 32_000)
        if (filename.isEmpty() || diff.isBlank() || !file.isNull("partial") && file.opt("partial") != false) complete = false
        line("File", filename)
        line("", diff)
    }
    val edits = optJSONArray("edit_changes")
    if (!isNull("edit_changes")) {
        if (edits == null || edits.length() > 40) complete = false
        else for (i in 0 until edits.length()) {
            val edit = edits.optJSONArray(i)
            if (edit == null || edit.length() != 3 || edit.opt(0) !is String || edit.optString(0).isBlank() ||
                !edit.isNull(1) && edit.opt(1) !is String || edit.opt(2) !is String) {
                complete = false
                continue
            }
            line("File", bounded(edit.getString(0)))
            if (!edit.isNull(1)) line("Before", bounded(edit.getString(1)))
            line("After", bounded(edit.getString(2)).ifEmpty { "(empty)" })
        }
    }
    if (!isNull("edit") && edits == null && isNull("file_diff")) line("Edit", bounded(get("edit").toString()))
    if (!isNull("boundary")) {
        val boundary = child("boundary")
        val mounts = boundary.child("mounts")
        val network = boundary.child("network")
        fun source(value: JSONObject) = when (value.text("source")) {
            "verified" -> "verified"
            "configured" -> "configured"
            else -> "not verified"
        }
        val hostName = when (boundary.text("host")) {
            "device" -> "Your computer"
            "tool_host" -> "Bot’s computer"
            else -> { complete = false; "Unknown computer" }
        }
        val availability = when (boundary.text("availability")) {
            "verified" -> "verified"
            "configured" -> "configured"
            "unavailable" -> { complete = false; "unavailable" }
            else -> "not verified"
        }
        line("Computer", "$hostName ($availability)")
        val files = when (mounts.text("scope")) {
            "host" -> "Entire host"
            "device" -> "Your whole computer"
            "listed" -> {
                val paths = mounts.namesOf("paths")
                if (paths.size != mounts.optJSONArray("paths")?.length() || paths.any { it.isBlank() }) {
                    complete = false
                    "Unknown"
                } else bounded(paths.joinToString()).ifEmpty { "No folders mounted" }
            }
            else -> "Unknown"
        }
        line("Files", "$files (${source(mounts)})")
        if (mounts.optBoolean("host_access")) lines += "Host access is on."
        val policy = when (network.text("policy")) {
            "unrestricted" -> "Unrestricted"
            "on" -> "On"
            "off" -> "Off"
            else -> "Unknown"
        }
        line("Network", "$policy (${source(network)})")
    }
    if (!isNull("rule_proposal")) {
        val rule = child("rule_proposal")
        if (rule.text("kind") == "command_patterns" && rule.text("scope") == "profile")
            line("Proposed rule for this Bot", bounded(rule.namesOf("pattern_keys").joinToString()))
        else complete = false
    }
    if (!complete) lines += "HQ can’t show or verify the complete request. Review it on the gateway."
    return ApprovalReview(heading, lines.joinToString("\n"), jobs, complete, sandbox)
}

/** Hermes treats a missing include list as approval for every job. */
internal fun Question.checkDecision(value: String, include: Set<Int>): JSONArray? {
    if (!approval || value == "deny") {
        if (include.isNotEmpty() || approval && value !in choices) throw GatewayError("Review the request.")
        return null
    }
    if (value != "once" || value !in choices || review?.complete != true)
        throw GatewayError("Review the request on the gateway.")
    val indices = review.jobs.map { it.index }.toSet()
    if (!indices.containsAll(include) || indices.isNotEmpty() && include.isEmpty())
        throw GatewayError("Choose which jobs to allow.")
    return if (include.isEmpty()) null else JSONArray(include.sorted())
}
