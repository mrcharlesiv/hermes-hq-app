package com.hqbot.android.work

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import com.hqbot.android.LocalWorkspaceChats
import com.hqbot.android.WorkspaceDetail
import org.json.JSONObject

internal val JSONObject.activeResult: Boolean get() = optBoolean("running") || optBoolean("is_active") ||
    status.lowercase() in setOf("claimed", "running")

internal fun JSONObject.canContinue(session: String): Boolean =
    !activeResult && !readOnly() && !isOutput && !optBoolean("archived") &&
        com.hqbot.android.library.validSession(session) && !session.startsWith("cron_output:") &&
        (isNull("session_id") || str("session_id") == session)

@Composable
private fun ContinueResult(state: Schedules, owner: String, session: String, jobId: String, title: String, inbox: Boolean) {
    val chats = LocalWorkspaceChats.current ?: return
    val host = state.host
    if (host.client.readOnly || host.client.demo) return
    Action("Continue in chat") {
        host.submit({ state.repo.confirmConversation(owner, session, jobId, inbox) }, state::failed) {
            val location = if (inbox) WorkspaceDetail.Delivery(owner, session)
                else WorkspaceDetail.Run(owner, jobId, session)
            if (!chats.show(owner, session, title, location))
                host.problem("This chat is unavailable. Check the Bot and refresh the result.")
        }
    }
}

internal fun Schedules.mark(item: Delivery, opened: Boolean = false) {
    val page = inbox.data ?: return
    if (host.busy || host.client.readOnly || item.readOnly || opened && !item.unread ||
        item.owner !in host.client.profiles || page.find(item.owner, item.session) !== item) return
    val read = item.unread
    val optimistic = page.withReadState(item, read)
    inbox.update { optimistic }
    host.submit({ repo.setRead(item.owner, item.session, read) }, { error ->
        // A concurrent refresh may have already supplied a newer page.
        inbox.update { if (it === optimistic) page else it }
        inbox.refresh()
        host.problem(error.workReason())
    }) {
        inbox.refresh()
        if (!opened) host.info(if (read) "Marked as read." else "Marked as unread.")
    }
}

@Composable
internal fun DeliveryResult(state: Schedules, owner: String, session: String) {
    val host = state.host
    val delivery = state.inbox.data?.find(owner, session)
    val output = remember(owner, session) { WorkLoad<String>() }
    fun refresh() {
        state.inbox.refresh()
        output.refresh()
    }
    Column(Modifier.fillMaxSize()) {
        DetailTop("Result") { WorkIcon(Icons.Outlined.Refresh, "Refresh delivery") { refresh() } }
        LoadStatus(state.inbox, "Inbox")
        if (delivery == null || owner !in host.client.profiles || state.inbox.error == INBOX_UNAVAILABLE) {
            if (!state.inbox.loading) EmptyGroup("Result unavailable", "The delivery may have left this Inbox.", "Refresh") { refresh() }
            return@Column
        }
        val row = delivery.row
        output.Load { state.repo.delivery(owner, session) }
        RefreshRunning(row.activeResult && !output.loading && !state.inbox.loading &&
            state.inbox.error == null && output.error == null) { refresh() }
        ResultBody(output, output.data.orEmpty(), delivery.title, owner, row.str("delivered_at"), row.str("preview"), row.activeResult) {
            if (!delivery.readOnly && !state.inbox.loading && state.inbox.error == null && !output.loading &&
                output.error == null && output.data != null && row.canContinue(session)) {
                ContinueResult(state, owner, session, row.str("job_id"), delivery.title, inbox = true)
            }
            if (!delivery.readOnly) Action(if (row.optBoolean("unread")) "Mark as read" else "Mark as unread", !state.inbox.loading) {
                state.mark(delivery)
            }
            val id = row.str("job_id")
            if (validJobId(id)) Action("View job") {
                val nested = Schedules(host).apply { pick(owner) }
                val runs = WorkLoad<List<JSONObject>>()
                host.push {
                    nested.jobs.Load(owner) { nested.repo.list(owner) }
                    JobDetails(nested, owner, id, runs)
                }
            }
        }
    }
}

@Composable
internal fun RunResult(state: Schedules, job: JSONObject, run: JSONObject) {
    val output = remember { WorkLoad<RunOutput>() }
    output.Load { state.repo.output(job, run) }
    val current = output.data?.run ?: run
    RefreshRunning(current.activeResult && !output.loading && output.error == null) { output.refresh() }
    Column(Modifier.fillMaxSize()) {
        DetailTop("Run result") {
            WorkIcon(Icons.Outlined.Refresh, "Refresh result", !output.loading) { output.refresh() }
        }
        ResultBody(output, output.data?.text.orEmpty(), masked(job.jobName), job.owner,
            current.str("started_at"), current.str("preview"), current.activeResult) {
            if (!job.readOnly() && !output.loading && output.error == null && output.data != null &&
                current.canContinue(current.runId)) {
                ContinueResult(state, job.owner, current.runId, job.id, masked(job.jobName), inbox = false)
            }
        }
    }
}

@Composable
private fun ResultBody(
    output: WorkLoad<*>, text: String, title: String, owner: String, timestamp: String, preview: String,
    running: Boolean, actions: @Composable () -> Unit = {}
) {
    val host = LocalWork.current
    val date = dateLabel(timestamp)
    val blocks = remember(text) { text.chunked(6000) }
    WorkList(Modifier.fillMaxSize().testTag("work.result")) {
        item {
            WorkGroup {
                Text(title, style = MaterialTheme.typography.titleLarge)
                Hint(parts(owner, date, if (running) "Running" else null))
                Actions {
                    actions()
                    if (!running && !output.loading && output.error == null && text.isNotBlank()) Action("Draft a follow-up") {
                        val prompt = "Help me follow up on “$title” (${parts(owner, date)}). Here’s the result I want to discuss."
                        val excerpt = text.take(5000) + if (text.length > 5000) "\n[Excerpt shortened]" else ""
                        host.draft("$prompt\n\n$excerpt")
                    }
                }
            }
            LoadStatus(output, "result")
            if (running) Hint("This job is still running. Refresh for new output.")
            if (text.isBlank() && preview.isNotBlank()) WorkGroup {
                Hint("Preview")
                SelectionContainer { Text(masked(preview)) }
            }
            if (output.data != null && text.isBlank() && !running) {
                EmptyGroup("No saved response", "This run hasn’t produced an assistant response.", "Refresh") { output.refresh() }
            }
        }
        // Bound layout work for long reports and allow selection without rendering remote content.
        items(blocks) { block ->
            SelectionContainer {
                Text(block, Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp),
                    style = MaterialTheme.typography.bodyLarge)
            }
        }
    }
}
