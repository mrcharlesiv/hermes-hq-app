package com.hqbot.android

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.SecureFlagPolicy
import com.hqbot.android.services.SecretInput
import kotlinx.coroutines.delay

@Composable private fun requestExpired(q: Question): Boolean {
    val expired by produceState(q.expired(), q) {
        value = q.expired()
        if (q.deadline > 0 && !value) {
            while (!q.expired()) delay((q.deadline - timeNow()).coerceIn(1L, 60_000L))
            value = true
        }
    }
    return expired
}

@Composable internal fun QuestionCard(m: HqModel, q: Question) {
    val chat = m.chat ?: return
    val expired = requestExpired(q)
    val staged = m.clarifications.get(chat, q)
    LaunchedEffect(expired, q) {
        if (expired) m.clarifications.remove(chat, q)
    }
    Surface(Modifier.fillMaxWidth().padding(6.dp),
        shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.primaryContainer) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(when {
                expired -> "Request expired"
                q.approval -> "Approval requested"
                q.sensitive -> "Protected input requested"
                q.fields.size > 1 -> "${q.fields.size} questions"
                else -> "Your input is needed"
            }, fontWeight = FontWeight.SemiBold)
            if (!q.sensitive) {
                Text(q.title, maxLines = 4, overflow = TextOverflow.Ellipsis)
                if (q.explanation.isNotEmpty()) Text(q.explanation, maxLines = 4, overflow = TextOverflow.Ellipsis,
                    style = MaterialTheme.typography.bodyMedium)
            }
            when {
                expired -> Text("This request can no longer be answered.")
                m.engine == Engine.OPENCLAW -> Text("Respond in OpenClaw")
                q.readOnly || m.readOnly -> Text("Review this request on the gateway.")
                else -> Button({ m.activeQuestion = q }, enabled = m.online && m.answering[q.id] != true) {
                    Text(when {
                        q.approval -> "Review request"
                        staged.isNotEmpty() -> "Continue answering"
                        else -> "Answer"
                    })
                }
            }
        }
    }
}

@Composable internal fun QuestionReview(m: HqModel, q: Question) {
    val chat = m.chat ?: return
    val expired = requestExpired(q)
    val fields = remember(q) { q.inputs() }
    var entries by remember(chat.thread.key, q) { mutableStateOf(m.clarifications.get(chat, q)) }
    var secret by remember(chat.thread.key, q) { mutableStateOf("") }
    var denying by remember(chat.thread.key, q) { mutableStateOf(false) }
    var reason by remember(chat.thread.key, q) { mutableStateOf("") }
    var selectedJobs by remember(chat.thread.key, q) { mutableStateOf(emptySet<Int>()) }
    val jobs = q.review?.jobs.orEmpty()
    val supported = m.supportsDecision(q)
    val response = if (q.sensitive) secret else q.clarificationResponse(entries)
    val busy = m.answering[q.id] == true
    val enabled = !busy && !expired && m.online && !m.readOnly && !q.readOnly && supported &&
        chat.runtime == q.session && q in chat.questions && (q.generation < 0 || q.generation == chat.generation)
    val dismiss = { m.activeQuestion = null }
    val confirm = { value: String ->
        if (enabled && m.chat?.thread?.key == chat.thread.key)
            m.answer(q, value, if (denying && value == "deny") reason else "",
                if (value == "once") selectedJobs else emptySet())
    }
    LaunchedEffect(expired, q) {
        if (expired) {
            m.clarifications.remove(chat, q)
            if (m.activeQuestion == q) m.activeQuestion = null
        }
    }
    AlertDialog(
        onDismissRequest = { if (!busy) dismiss() },
        properties = DialogProperties(securePolicy = if (q.protectedInput) SecureFlagPolicy.SecureOn else SecureFlagPolicy.Inherit),
        title = { Text(when {
            denying && q.accessTarget != null -> q.accessTarget.denialTitle
            q.approval -> "Review request"
            else -> "Answer " + m.bot?.name.orEmpty()
        }) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(m.account!!.name + " · " + m.bot?.name.orEmpty(), color = muted)
                if (q.fields.isEmpty()) {
                    if (q.sensitive) Text(q.title)
                    else SelectionContainer { Text(q.title, fontFamily = if (q.approval) FontFamily.Monospace else FontFamily.Default) }
                }
                if (q.explanation.isNotBlank()) Text(q.explanation)
                if (!supported) Text("Review this request on the gateway.", color = muted)
                if (jobs.isNotEmpty()) {
                    val choose = enabled && "once" in q.choices
                    if (choose) Text("Choose which jobs to allow. Other jobs will be skipped.", color = muted)
                    jobs.forEach { job ->
                        val checked = job.index in selectedJobs
                        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).toggleable(checked, enabled = choose, role = Role.Checkbox) {
                            selectedJobs = if (it) selectedJobs + job.index else selectedJobs - job.index
                        }.padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(checked, null, enabled = choose)
                            Column(Modifier.padding(start = 10.dp)) {
                                Text(job.name.ifBlank { "Job " + job.index }, fontWeight = FontWeight.SemiBold)
                                if (job.summary.isNotBlank()) Text(job.summary)
                            }
                        }
                    }
                }
                if (q.sensitive) Text("Only answer if you trust this request. Your response goes to the connected gateway and isn’t saved here.",
                    style = MaterialTheme.typography.bodySmall, color = muted)
                if (denying) {
                    Text("You can tell " + m.bot?.name.orEmpty() + " why you denied access.", color = muted)
                    OutlinedTextField(reason, { if (it.codePointCount(0, it.length) <= 500) reason = it },
                        label = { Text("Reason (optional)") }, singleLine = true, enabled = enabled,
                        modifier = Modifier.fillMaxWidth())
                } else if (q.sensitive) {
                    SecretInput("Protected answer", secret, enabled) { secret = it }
                } else if (!q.approval) {
                    fields.forEachIndexed { index, field ->
                        key(field.key) {
                            if (index > 0) HorizontalDivider()
                            if (q.fields.isNotEmpty()) Text(field.question, fontWeight = FontWeight.SemiBold)
                            if (field.locked != null) Text(if (q.protectedInput) "Answered" else "Answered · " + field.locked, color = muted)
                            else ClarificationField(field, entries[field.key] ?: ClarificationEntry(), enabled) { changed ->
                                val latest = m.chat
                                if (latest != null && latest.thread.key == chat.thread.key && q in latest.questions && !busy) {
                                    entries = entries + (field.key to changed)
                                    m.clarifications.put(latest, q, entries)
                                }
                            }
                        }
                    }
                }
                if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
            }
        }, confirmButton = {
            if (q.approval) {
                if (denying) TextButton({ confirm("deny") }, enabled = enabled) {
                    Text("Deny", color = MaterialTheme.colorScheme.error)
                } else if ("once" in q.choices) TextButton({ confirm("once") },
                    enabled = enabled && (jobs.isEmpty() || selectedJobs.isNotEmpty())) {
                    Text(if (q.review?.sandboxAccess == true) "Allow access" else "Allow once")
                }
            } else TextButton({ confirm(response) }, enabled = enabled && response.isNotBlank()) { Text("Send answer") }
        }, dismissButton = {
            Row {
                TextButton(dismiss, enabled = !busy) { Text(if (q.kind == "clarify" && !q.protectedInput && entries.isNotEmpty()) "Later" else "Cancel") }
                if (!q.approval) TextButton({ confirm("") }, enabled = enabled) { Text(if (q.sensitive) "Decline" else "Skip") }
                if (q.approval && !denying && "deny" in q.choices) TextButton({
                    if (q.accessTarget != null) denying = true else confirm("deny")
                }, enabled = enabled) {
                    Text("Deny", color = MaterialTheme.colorScheme.error)
                }
            }
        })
}

@Composable private fun ClarificationField(
    field: PromptField, entry: ClarificationEntry, enabled: Boolean, change: (ClarificationEntry) -> Unit
) {
    if (field.multiple) Text("Choose all that apply", color = muted)
    for (choice in field.options) {
        FilterChip(enabled = enabled, selected = choice in entry.picks,
            onClick = { change(entry.select(field, choice)) }, label = { Text(choice) })
    }
    OutlinedTextField(entry.typed, { change(entry.write(field, it)) }, enabled = enabled,
        label = { Text(if (field.options.isEmpty()) "Answer" else "Something else") },
        modifier = Modifier.fillMaxWidth().testTag("clarify." + field.key), maxLines = 6,
        shape = RoundedCornerShape(16.dp))
}
