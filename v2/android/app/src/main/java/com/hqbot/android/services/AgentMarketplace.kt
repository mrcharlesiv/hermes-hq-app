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
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

private const val UPDATE = "You’re browsing the public catalog. Update Hermes on this gateway to add agents."
private const val READ_ONLY = "This gateway is read-only. You can browse agents and view their details."
private val views = listOf("Explore", "Installed")

@Composable
internal fun AgentMarketplace(ui: ServiceUi, onCreated: (AgentEntry, String) -> Unit) {
    // Own the read above the detail so Back restores the exact list, query and scroll position.
    val data = readService(ui, failure = "Couldn’t load agents. Check the gateway connection and try again.") { agents() }
    val page = ui.page
    val render = page.body
    if (render != null) {
        key(page) { render(ui) }
        return
    }
    val catalog = data.value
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
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val scale = LocalDensity.current.fontScale.coerceAtLeast(1f)
        val columns = ((maxWidth.value - 18) / (166 * scale)).toInt().coerceIn(1, 3)
        ServiceList(ui, "Search agents", controls = {
            if (showFilters) Filters(ui, views, "view")
        }) {
            feedback(data, "Finding agents…")
            if (catalog == null) return@ServiceList
            when {
                catalog.publicOnly -> item { Hint(UPDATE) }
                !ui.gateway.writable || !catalog.editable -> item { Hint(READ_ONLY) }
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
                        AgentCard(entry, catalog.copies(entry.id), ui.demo, Modifier.weight(1f).fillMaxHeight()) {
                            ui.open(entry.title) { detail -> AgentDetail(detail, entry.id, data, onCreated) }
                        }
                    }
                    repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
            entries("No longer listed", unlisted) { InstalledCopy(it) }
        }
    }
}

@Composable
private fun AgentCard(entry: AgentEntry, copies: List<AgentCopy>, demo: Boolean, modifier: Modifier, open: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    Surface(onClick = open, modifier = modifier.testTag("agent.${entry.id}").semantics { role = Role.Button },
        color = colors.surfaceContainer, contentColor = colors.onSurface, shape = RoundedCornerShape(16.dp),
        border = BorderStroke(.6.dp, colors.outlineVariant)) {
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
private fun AgentDetail(ui: ServiceUi, id: String, data: ServiceData<AgentCatalog>, onCreated: (AgentEntry, String) -> Unit) {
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
        entries("Installed copies", catalog.copies(id)) { InstalledCopy(it) }
        if (agent.job.isNotEmpty() || agent.limits.isNotEmpty() || agent.instructions.isNotEmpty()) section("How it works") {
            for (text in listOf(agent.job, agent.limits, agent.instructions).filter { it.isNotEmpty() }.distinct()) Hint(text)
        }
        agentNotes("Skills", agent.skills)
        agentNotes("Conversation starters", agent.starters)
        agentNotes("Requirements", agent.requirements)
        if (agent.serverReview.isNotEmpty()) section("MCP servers") {
            for (line in agent.serverReview) Hint(line)
        }
        if (agent.toolsets.isNotEmpty()) section("Toolsets") { Hint(agent.toolsets.joinToString { human(it) }) }
        agentNotes("Routines · start paused", agent.routines)
        if (!ui.demo) section("") {
            ServiceRow("View on Hermes Marketplace", icon = Icons.AutoMirrored.Outlined.OpenInNew) { ui.website(agent.website) }
        }
        when {
            catalog.publicOnly -> item { Hint(UPDATE) }
            !ui.gateway.writable || !catalog.editable -> item { Hint(READ_ONLY) }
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
    }
}
