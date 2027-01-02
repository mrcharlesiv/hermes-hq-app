package com.hqbot.android.services

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.OpenInNew
import androidx.compose.material.icons.outlined.CheckCircleOutline
import androidx.compose.material.icons.outlined.SmartToy
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.hqbot.android.ActionPage
import org.json.JSONObject

private const val UPDATE = "This version of Hermes can’t install full agents from the Marketplace."
private const val INSTRUCTIONS_ONLY = "The new Bot will use this gateway’s default tools. No Marketplace skills, routines or integrations will be installed."
private const val READ_ONLY = "This gateway is read-only. You can browse agents and view their details."
private val views = listOf("Explore", "Installed")

@Composable
internal fun AgentMarketplace(ui: ServiceUi, onCreated: (AgentEntry, String) -> Unit) {
    // Own the read above the detail so Back restores the exact list, query and scroll position.
    val assets = LocalContext.current.assets
    val data = readService(ui, failure = "Couldn’t load agents. Check the gateway connection and try again.") {
        agents(loadPins = { assets.open("agentInstructions.json").bufferedReader().use { JSONObject(it.readText()) } })
    }
    val catalog = data.value
    val updateAvailable by rememberUpdatedState(
        catalog != null && catalog.canUsePublicCatalog && !data.loading && data.error.isEmpty() &&
            readService(ui, catalog) { canReviewAgentUpdate(catalog) }.value == true
    )
    val page = ui.page
    val render = page.body
    if (render != null) {
        key(page) { render(ui) }
        return
    }
    val query = page.query
    val showFilters = catalog != null && (!catalog.publicOnly || catalog.installed.isNotEmpty())
    val installed = showFilters && page.choice("view", views) == "Installed"
    val visible = remember(catalog, query, installed) {
        catalog?.entries?.filter { agent ->
            val copies = catalog.copies(agent.id)
            (!installed || copies.isNotEmpty()) && (query.isBlank() || agent.matchesQuery(query, copies))
        }.orEmpty()
    }
    val unlisted = if (!installed) emptyList() else catalog.installed.filter { copy ->
        catalog.entries.none { it.id == copy.id } && matches(query, copy.id, copy.title, "@${copy.name}")
    }
    fun open(entry: AgentEntry) {
        if (ui.page === page && data.value === catalog) {
            ui.open(entry.title) { detail -> AgentDetail(detail, entry.id, data, updateAvailable, onCreated) }
        }
    }
    val first = visible.firstOrNull()?.takeIf { query.isNotBlank() }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val scale = LocalDensity.current.fontScale.coerceAtLeast(1f)
        val columns = ((maxWidth.value - 18) / (166 * scale)).toInt().coerceIn(1, 3)
        ServiceList(ui, ActionPage.AGENTS.search, controls = {
            if (showFilters) Filters(ui, views, "view")
        }, actionPage = ActionPage.AGENTS, openFirst = first?.let { { open(it) } }) {
            feedback(data, "Finding agents…")
            if (catalog == null) return@ServiceList
            when {
                !ui.gateway.writable || !catalog.editable -> item { Hint(READ_ONLY) }
                catalog.publicOnly -> item { AgentUpdate(ui, catalog, updateAvailable) }
            }
            if (visible.isEmpty() && unlisted.isEmpty()) item {
                Hint(when {
                    query.isNotBlank() -> "No matching agents. Try a different name, skill or category."
                    installed -> "No agents installed yet. Choose Explore to find an agent."
                    else -> "Hermes has no agents to show. Refresh to check again."
                })
            }
            items(visible.chunked(columns), key = { "agent-row-" + it.first().id }) { row ->
                Row(Modifier.fillMaxWidth().padding(vertical = 5.dp).height(IntrinsicSize.Min),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    for (entry in row) {
                        AgentCard(entry, catalog.copies(entry.id), ui.demo, entry === first,
                            Modifier.weight(1f).fillMaxHeight()) { open(entry) }
                    }
                    repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
            entries("No longer listed", unlisted) { InstalledCopy(it) }
        }
    }
}

@Composable
private fun AgentCard(entry: AgentEntry, copies: List<AgentCopy>, demo: Boolean, first: Boolean,
                      modifier: Modifier, open: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    Surface(onClick = open, modifier = modifier.testTag("agent.${entry.id}").semantics {
        role = Role.Button
        if (first) selected = true
    },
        color = colors.surfaceContainer, contentColor = colors.onSurface, shape = RoundedCornerShape(16.dp),
        border = if (first) BorderStroke(2.dp, colors.primary) else BorderStroke(.6.dp, colors.outlineVariant)) {
        Column {
            AgentArt(entry, demo)
            Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Text(details(entry.category, entry.tier), color = colors.onSurfaceVariant,
                    style = MaterialTheme.typography.labelMedium)
                Text(entry.title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                Text(entry.description, style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant,
                    maxLines = 4, overflow = TextOverflow.Ellipsis)
                if (copies.isNotEmpty()) Row(verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    Icon(Icons.Outlined.CheckCircleOutline, null, Modifier.size(16.dp), tint = colors.tertiary)
                    Text("Installed · " + copies.joinToString { "@${it.name}" },
                        style = MaterialTheme.typography.labelMedium)
                }
            }
        }
    }
}

@Composable
private fun InstalledCopy(copy: AgentCopy) {
    ServiceRow(details(copy.title, "@${copy.name}"), copy.recalled, Icons.Outlined.SmartToy,
        details(copy.id, copy.version), danger = copy.recalled.isNotBlank())
}

private fun LazyListScope.agentNotes(title: String, notes: List<AgentNote>) {
    entries(title, notes) { ServiceRow(it.title, it.detail, status = it.status) }
}

@Composable
private fun AgentUpdate(ui: ServiceUi, catalog: AgentCatalog, available: Boolean) {
    val maintenance = LocalChannelMaintenance.current
    if (available && maintenance != null) {
        ServiceRow("Update Hermes", "Check for an update on this gateway to install full agents.", enabled = !ui.busy) {
            if (catalog.canUsePublicCatalog) ui.open("Update Hermes") { maintenance(it) }
        }
    } else Hint(UPDATE)
}

@Composable
private fun AgentDetail(ui: ServiceUi, id: String, data: ServiceData<AgentCatalog>, updateAvailable: Boolean,
                        onCreated: (AgentEntry, String) -> Unit) {
    val catalog = data.value
    val agent = catalog?.entries?.singleOrNull { it.id == id }
    var handle by remember(id) { mutableStateOf(catalog?.suggested(id, ui.gateway.agentHandles).orEmpty()) }
    ServiceList(ui) {
        feedback(data, "Checking the agent listing…")
        if (catalog == null || agent == null) {
            item { Hint("This agent is no longer listed. Go back to see the latest catalog.") }
            return@ServiceList
        }
        item {
            Group {
                BoxWithConstraints(Modifier.fillMaxWidth()) {
                    val info: @Composable () -> Unit = {
                        ServiceRow(agent.description, agent.author, status = details(agent.category, agent.release))
                    }
                    if (maxWidth >= 500.dp && LocalDensity.current.fontScale < 1.5f) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            AgentArt(agent, ui.demo, Modifier.weight(2f))
                            Box(Modifier.weight(3f)) { info() }
                        }
                    } else Column {
                        AgentArt(agent, ui.demo)
                        info()
                    }
                }
            }
        }
        if (catalog.canAddInstructions(agent)) section("New Bot") {
            Hint(INSTRUCTIONS_ONLY)
            val issue = catalog.problemFor(handle, ui.gateway.agentHandles)
            Field("Profile handle", handle, enabled = !ui.busy, limit = 64) { handle = it }
            if (issue != null) Hint(issue, error = true)
            Action("Add with instructions only", enabled = !ui.busy && !data.loading && data.error.isEmpty() && issue == null) {
                val name = handle
                fun checkListing() = insist(data.value === catalog && !data.loading && data.error.isEmpty() && handle == name, CHANGED)
                ui.runTask("Verifying instructions…") {
                    checkListing()
                    val review = AgentInstructionReview.load(catalog, agent, name)
                    checkListing()
                    val summary = listOf(details(agent.title, agent.author, agent.release), agent.description,
                        "Hermes will create a separate Bot on this gateway. $INSTRUCTIONS_ONLY " +
                            "Your chat with @${ui.bot} stays open. No credentials or chats will be copied. " +
                            "Hermes may still use shared sign-ins on this gateway.")
                        .filter { it.isNotBlank() }.joinToString("\n\n")
                    ui.review = ServiceReview("Create @$name?", summary, "Create Bot", false, emptyList(), review.soul) {
                        checkListing()
                        val warning = ui.gateway.createInstructionBot(review)
                        onCreated(agent, name)
                        val next = if (warning) "Hermes reported a setup issue. Check this Bot’s settings." else "Find it in Bots."
                        ui.done("Created @$name with instructions only. $next", back = true, refresh = false)
                    }
                }
            }
        }
        if (catalog.publicOnly && ui.gateway.writable && catalog.editable) {
            if (catalog.canUsePublicCatalog && agent.instructionPin == null && catalog.copies(id).none { it.recalled.isNotBlank() }) {
                item { Hint("HQ has no verified instructions for this release.") }
            }
            item { AgentUpdate(ui, catalog, updateAvailable) }
        }
        entries("Installed copies", catalog.copies(id)) { InstalledCopy(it) }
        if (agent.job.isNotEmpty() || agent.limits.isNotEmpty() || agent.instructions.isNotEmpty()) section("How it works") {
            for (text in listOf(agent.job, agent.limits, agent.instructions).filter { it.isNotEmpty() }.distinct()) Hint(text)
        }
        agentNotes("Skills", agent.skills)
        agentNotes("Conversation starters", agent.starters)
        agentNotes("Requirements", agent.requirements)
        if (!agent.pluginsComplete) item {
            Hint("Hermes did not provide a complete listing for review.")
            ServiceRow("Refresh agents", enabled = !data.loading && !ui.busy, onClick = data::retry)
        }
        if (agent.serverReview.isNotEmpty()) section("MCP servers") {
            for (line in agent.serverReview) Hint(line)
        }
        if (agent.toolsets.isNotEmpty()) section("Toolsets") { Hint(agent.toolsets.joinToString { human(it) }) }
        agentNotes("Routines · start paused", agent.routines)
        when {
            !ui.gateway.writable || !catalog.editable -> item { Hint(READ_ONLY) }
            catalog.publicOnly -> Unit
            !catalog.canAdd(agent) -> item { Hint("Hermes isn’t offering new copies of this agent.") }
            else -> section("New profile") {
                val issue = catalog.problemFor(handle, ui.gateway.agentHandles)
                val ready = !ui.busy && !data.loading && data.error.isEmpty()
                Field("Profile handle", handle, enabled = !ui.busy, limit = 64) { handle = it }
                if (issue != null) Hint(issue, error = true)
                Action("Review new profile", enabled = ready && issue == null) {
                    val name = handle
                    val review = buildList {
                        add(details(agent.title, agent.author, agent.release))
                        add("Hermes will create a separate profile on this gateway. Your chat with @${ui.bot} stays open. No API keys or chat history will be copied.")
                        if (agent.toolsets.isNotEmpty()) add("Listed toolsets include " + agent.toolsets.joinToString() + ".")
                        addAll(agent.serverReview)
                        addAll(agent.pluginReview)
                        if (agent.requirements.isNotEmpty()) add("Check the listed requirements before connecting accounts or enabling plugins.")
                        if (agent.routines.isNotEmpty()) add("Routines start paused.")
                    }
                    ui.confirm("Create @$name?", review.joinToString("\n\n"), "Create profile") {
                        insist(data.value === catalog && !data.loading && data.error.isEmpty(), CHANGED)
                        val warnings = ui.gateway.createAgent(catalog, agent, name)
                        onCreated(agent, name)
                        ui.done((listOf("Created @$name.") + warnings).joinToString(" "), back = true)
                    }
                }
            }
        }
        if (!ui.demo) section("") {
            ServiceRow("View on Hermes Marketplace", icon = Icons.AutoMirrored.Outlined.OpenInNew) { ui.website(agent.website) }
        }
    }
}
