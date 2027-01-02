package com.hqbot.android.services

import com.hqbot.android.GatewayError
import com.hqbot.android.profiles.handleProblem
import com.hqbot.android.profiles.suggestCopy
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

internal const val AGENT_CATALOG = "/api/profiles/catalog"
internal const val AGENT_HOST = "nousresearch.github.io"
private const val FEED = "/hermes-agent/docs/api/agents.json"
private const val ART = "/hermes-agent/docs/api/agent-art/"
private val slug = Regex("[a-z0-9_-]{1,64}")
private val revision = Regex("[a-f0-9]{40}")

internal fun agentPublisherPath(path: String) = path == FEED ||
    (path.startsWith(ART) && path.endsWith(".webp") && slug.matches(path.removePrefix(ART).removeSuffix(".webp")))

internal data class AgentNote(val title: String, val detail: String, val status: String = "")
internal data class AgentCopy(val id: String, val name: String, val title: String, val version: String, val recalled: String)
internal data class AgentEntry(
    val id: String, val title: String, val description: String, val category: String, val maintainer: String,
    val tier: String, val version: String, val sha: String, val art: String?, val tags: List<String>,
    val instructions: String, val job: String, val limits: String, val skills: List<AgentNote>,
    val starters: List<AgentNote>, val requirements: List<AgentNote>, val toolsets: List<String>,
    val routines: List<AgentNote>, val serverReview: List<String>, val pluginReview: List<String>,
    val pluginsComplete: Boolean, val available: Boolean,
    val instructionPin: AgentInstructionPin?,
) {
    val website get() = "https://hermesagent.com/marketplace/agents/$id"
    val release get() = details(version, sha.take(12))
    val author get() = details(maintainer, tier)

    fun matchesQuery(query: String, copies: List<AgentCopy>) = matches(query, id, title, description, category,
        maintainer, tier, tags.joinToString(" "), toolsets.joinToString(" "),
        (skills + starters + requirements + routines).joinToString(" ") { it.title + " " + it.detail },
        copies.joinToString(" ") { "Installed @${it.name} ${it.title}" })
}

internal data class AgentCatalog(val entries: List<AgentEntry>, val installed: List<AgentCopy>,
                                 val publicOnly: Boolean, val editable: Boolean, val owner: ServiceGateway) {
    fun copies(id: String) = installed.filter { it.id == id }
    private fun listed(agent: AgentEntry) = entries.singleOrNull { it.id == agent.id } === agent &&
        copies(agent.id).none { it.recalled.isNotBlank() }
    fun canAdd(agent: AgentEntry) = !publicOnly && editable && agent.available && listed(agent)
    val canUsePublicCatalog get() = publicOnly && editable && owner.canAddPublicAgent
    fun canAddInstructions(agent: AgentEntry) = canUsePublicCatalog && agent.available && agent.instructionPin != null && listed(agent)

    private fun taken(profiles: Collection<String>) = profiles + installed.map { it.name }
    fun problemFor(name: String, profiles: Collection<String>) = handleProblem(name, taken(profiles))
    fun suggested(id: String, profiles: Collection<String>) =
        if (problemFor(id, profiles) == null) id else suggestCopy(id, taken(profiles).toSet())
}

// A command is a vector of arguments, never a shell string. Show only the names of the
// environment variables and headers. Incomplete or redacted targets prevent creation.
private fun serverReview(item: JSONObject): String? {
    val name = item.text("name").ifBlank { return null }
    val command = item.raw("command")
    val address = item.raw("url")
    val target = when {
        command.isNotBlank() && address.isEmpty() -> {
            val args = item.strings("args")
            if (!item.isNull("args") && args.size != item.optJSONArray("args")?.length()) return null
            JSONArray(listOf(command) + args).toString()
        }
        command.isEmpty() && address.isNotBlank() -> {
            val uri = runCatching { java.net.URI(address) }.getOrNull() ?: return null
            if (uri.scheme !in setOf("https", "http") || uri.userInfo != null || uri.host.isNullOrEmpty()) return null
            address
        }
        else -> return null
    }
    if (publicText(target, 16_384) != target) return null
    val keys = listOf("headers", "env").flatMap { item.nested(it).namesList() }.map { publicText(it) }
    return listOf(name, target, keys.joinToString()).filter { it.isNotEmpty() }.joinToString("\n")
}

// A non-text recall signal must not disappear when preparing the display string.
private fun JSONObject.recall(): String = when {
    isNull("recalled") || opt("recalled") == false || opt("recalled") == "" -> ""
    else -> text("recalled").ifBlank { "Recalled" }
}

private fun agentEntry(row: JSONObject, pins: JSONObject?, recalled: Set<String>): AgentEntry? {
    val id = row.raw("name").takeIf(slug::matches) ?: return null
    val art = "$ART$id.webp"
    val hasArt = row.flag("bundled") || row.raw("avatarPath") in setOf(
        "/docs/api/agent-art/$id.webp", art, "https://$AGENT_HOST$art")
    fun notes(key: String, kind: String = "") = row.rows(key).mapNotNull { note ->
        val name = note.text("title").ifBlank { note.text("name") }.ifBlank { note.text("slug") }
        if (name.isBlank()) return@mapNotNull null
        val status = when {
            key == "routines" -> details(note.text("schedule"), note.text("deliver"))
            kind.isEmpty() -> ""
            else -> details(kind, when (note.opt("required")) {
                true -> "Required"
                false -> "Optional"
                else -> null
            })
        }
        AgentNote(name, note.text("description"), status)
    }
    // Hermes PluginDecl defaults only an omitted flag, after validating the revision.
    var pluginsComplete = true
    val plugins = row.rows("plugins").mapNotNull { item ->
        val name = item.text("name").ifBlank { item.text("slug") }.ifBlank { return@mapNotNull null }
        val ref = item.raw("ref").takeIf(revision::matches)
        val invalidRef = item.has("ref") && ref == null
        val required = if (!item.has("required") && !invalidRef) ref != null else item.opt("required") as? Boolean
        if (invalidRef || required == null) pluginsComplete = false
        val status = when (required) {
            true -> "Required"
            false -> "Optional"
            null -> "Requirement unknown"
        }
        val note = listOfNotNull(item.text("description").ifBlank { null }, ref).joinToString("\n")
        AgentNote(name, note, details("Plugin", status))
    }
    if (row.has("plugins") && plugins.size != row.optJSONArray("plugins")?.length()) pluginsComplete = false
    val requirements = buildList {
        row.text("requiresHermes").takeIf { it.isNotBlank() }?.let { add(AgentNote("Hermes", it)) }
        addAll(notes("connectors", "App"))
        addAll(plugins)
        addAll(notes("mcpServers", "MCP server"))
        addAll(notes("envRequires", "Environment variable"))
    }
    val starters = row.rows("starters").mapNotNull {
        val prompt = it.text("prompt", 1200)
        if (prompt.isEmpty()) null else AgentNote(it.text("label").ifBlank { "Try asking" }, prompt)
    }
    val version = row.raw("version")
    val sha = row.raw("sha")
    if (listOf(version, sha).any { it.isNotEmpty() && (!safeId(it) || it.length > 128 || publicText(it) != it) }) return null
    val reviewed = row.rows("mcpServers").mapNotNull(::serverReview)
    val complete = row.isNull("mcpServers") || row.optJSONArray("mcpServers")?.length() == reviewed.size
    val servers = if (reviewed.isEmpty()) emptyList() else listOf(
        if (row.flag("bundled") && row.raw("tier") == "official") "MCP servers for this bundled official agent start enabled."
        else "MCP servers start switched off."
    ) + reviewed
    val tools = row.labels("toolsets")
    val pinned = if (sha.isEmpty()) row.flag("bundled") else revision.matches(sha)
    val eligible = row.editable() && row.recall().isEmpty() && id !in recalled
    return AgentEntry(id, row.text("title", 120).ifEmpty { human(id) }, row.text("description", 1200),
        human(row.text("category")), row.text("maintainer", 120), human(row.text("tier", 32)), version, sha,
        art.takeIf { hasArt }, row.labels("tags"), row.text("instructions", 4000), row.text("job", 1200),
        row.text("notMyJob", 1200), (notes("skills") + notes("playbooks")).distinct(), starters,
        requirements, tools, notes("routines"), servers,
        plugins.map { listOf(details(it.title, it.status), it.detail).filter(String::isNotEmpty).joinToString("\n") },
        pluginsComplete, complete && pluginsComplete && pinned && version.isNotEmpty() &&
            tools.isNotEmpty() && row.text("title").isNotEmpty() && eligible,
        if (eligible && pins != null) AgentInstructionPin.match(pins, row) else null)
}

private suspend fun publishedAgents(): JSONArray = publisherRequest(AGENT_HOST, FEED) {
    JSONArray(it.limitedText(2 * 1024 * 1024))
}

internal suspend fun ServiceGateway.agents(
    loadPins: () -> JSONObject? = { null }, published: suspend () -> JSONArray = ::publishedAgents,
): AgentCatalog {
    val response = try {
        request(AGENT_CATALOG).accepted()
    } catch (e: GatewayError) {
        if (demo || e.code !in setOf(404, 405, 501)) throw e
        null
    }
    val publicOnly = response == null || response.isNull("entries")
    if (response != null) insist(response.optJSONArray("installed") != null)
    val entries = if (publicOnly) {
        insist(!demo)
        published()
    } else response?.optJSONArray("entries") ?: problem("Hermes returned an incomplete agent catalog. Refresh to try again.")
    val pins = if (publicOnly) withContext(Dispatchers.IO) { optionalRead { loadPins() } } else null
    checkScope()
    val owner = this
    return withContext(Dispatchers.Default) {
        // Honor a recall even when an older gateway omits the installed handle.
        val installed = response?.rows("installed").orEmpty()
        val recalled = installed.filter { it.recall().isNotEmpty() }.map { it.raw("id") }.toSet()
        val agents = (0 until entries.length()).mapNotNull { entries.optJSONObject(it) }
            .sortedBy { row -> row.count("featured")?.takeIf { it > 0 } ?: Int.MAX_VALUE }
            .mapNotNull { agentEntry(it, pins, recalled) }
        val copies = installed.mapNotNull {
            val id = it.raw("id").takeIf(slug::matches) ?: return@mapNotNull null
            val name = it.raw("name").takeIf(::botId) ?: return@mapNotNull null
            AgentCopy(id, name, it.text("display_name"), it.text("version"), it.recall())
        }
        val unique = agents.groupBy { it.id }.values.mapNotNull { it.singleOrNull() }
        insist(unique.isNotEmpty() || entries.length() == 0, "The agent list couldn’t be read. Refresh to try again.")
        // Only a known missing endpoint or a valid installed-only response identifies an older gateway.
        val editable = response == null || response.editable() && (!publicOnly || !response.has("entries"))
        AgentCatalog(unique, copies, publicOnly, editable, owner)
    }
}

internal suspend fun ServiceGateway.createAgent(catalog: AgentCatalog, agent: AgentEntry, name: String): List<String> {
    checkScope()
    insist(catalog.owner === this && writable && catalog.canAdd(agent), CHANGED)
    catalog.problemFor(name, agentHandles)?.let { problem(it) }
    val body = obj("id" to agent.id, "name" to name,
        "expected_version" to agent.version, "expected_sha" to agent.sha.ifBlank { null })
    val result = try {
        request(AGENT_CATALOG, "POST", body).accepted()
    } catch (e: GatewayError) {
        when (e.code) {
            409, 412 -> problem("The handle or listing changed. Refresh and review it again.")
            401, 403 -> problem("This connection can’t create profiles. Check your access and try again.")
            else -> throw e
        }
    }
    insist(result.raw("name") == name, UNCONFIRMED)
    return result.labels("warnings").take(3)
}
