package com.hqbot.android.services

import com.hqbot.android.maintenance.GatewayHealth
import com.hqbot.android.maintenance.MaintenanceRoute
import java.io.IOException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.Authenticator
import okhttp3.Call
import okhttp3.CookieJar
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject

private const val LIMIT = 64 * 1024L
private const val UNVERIFIED = "Couldn’t verify these instructions. No Bot was created."

// Never reuse the signed-in gateway client. Reject non-200 responses at the network
// boundary, including a 503 with Retry-After: 0 that OkHttp could otherwise repeat.
private val instructionsClient by lazy {
    OkHttpClient.Builder()
        .cookieJar(CookieJar.NO_COOKIES)
        .authenticator(Authenticator.NONE).proxyAuthenticator(Authenticator.NONE)
        .followRedirects(false).followSslRedirects(false).retryOnConnectionFailure(false)
        .callTimeout(30, TimeUnit.SECONDS)
        .addNetworkInterceptor { chain ->
            val response = chain.proceed(chain.request())
            if (response.code != 200) {
                response.close()
                throw IOException()
            }
            response
        }.build()
}

internal class AgentInstructionPin private constructor(
    private val id: String, private val revision: String, private val sha256: String,
) {
    companion object {
        fun match(manifest: JSONObject, row: JSONObject): AgentInstructionPin? {
            val id = row.raw("name")
            val revision = manifest.raw("revision")
            val pin = manifest.optJSONObject("agents")?.optJSONObject(id) ?: return null
            val hash = pin.raw("sha256")
            if (!id.matches(Regex("[a-z0-9][a-z0-9_-]{0,63}")) || !revision.matches(Regex("[a-f0-9]{40}")) ||
                !hash.matches(Regex("[a-f0-9]{64}")) || !row.flag("bundled") || row.opt("published") == false ||
                listOf("repo", "sha", "subdir").any { !row.isNull(it) && row.opt(it) != "" } ||
                listOf("tier", "version").any { pin.raw(it).isBlank() || row.opt(it) != pin.raw(it) }) return null
            return AgentInstructionPin(id, revision, hash)
        }
    }

    suspend fun fetch(client: Call.Factory): String = withContext(Dispatchers.IO) {
        val request = Request.Builder()
            .url("https://raw.githubusercontent.com/NousResearch/hermes-agent/$revision/agent-catalog/bundled/$id/SOUL.md")
            .header("Accept", "text/plain").header("Accept-Encoding", "identity").build()
        try {
            client.newCall(request).execute().use { response ->
                val body = response.body ?: problem(UNVERIFIED)
                insist(response.code == 200 && body.contentLength() <= LIMIT, UNVERIFIED)
                val source = body.source()
                insist(!source.request(LIMIT + 1), UNVERIFIED)
                val bytes = source.readByteString()
                insist(bytes.sha256().hex() == sha256, UNVERIFIED)
                val text = bytes.toByteArray().decodeToString(throwOnInvalidSequence = true)
                insist(text.isNotBlank() && '\u0000' !in text, UNVERIFIED)
                text
            }
        } catch (_: IOException) {
            problem(UNVERIFIED)
        }
    }
}

/** The exact verified text shown for approval is the only source of the new Bot’s instructions. */
internal class AgentInstructionReview private constructor(
    private val catalog: AgentCatalog, private val agent: AgentEntry, val name: String, val soul: String,
) {
    private val consumed = AtomicBoolean()

    companion object {
        suspend fun load(catalog: AgentCatalog, agent: AgentEntry, name: String,
                         client: Call.Factory = instructionsClient): AgentInstructionReview {
            catalog.checkInstructions(agent, name)
            val soul = (agent.instructionPin ?: problem(CHANGED)).fetch(client)
            catalog.checkInstructions(agent, name)
            return AgentInstructionReview(catalog, agent, name, soul)
        }
    }

    suspend fun consume(gateway: ServiceGateway): JSONObject {
        insist(consumed.compareAndSet(false, true) && gateway === catalog.owner, CHANGED)
        catalog.checkInstructions(agent, name)
        return obj("name" to name, "description" to agent.description, "soul" to soul,
            "no_skills" to true, "no_alias" to true, "mirror_credentials" to false, "share_auth" to false)
    }
}

private suspend fun AgentCatalog.checkInstructions(agent: AgentEntry, name: String) {
    currentCoroutineContext().ensureActive()
    owner.checkScope()
    insist(canAddInstructions(agent), CHANGED)
    problemFor(name, owner.agentHandles)?.let { problem(it) }
}

internal suspend fun ServiceGateway.canReviewAgentUpdate(catalog: AgentCatalog): Boolean {
    if (catalog.owner !== this || !catalog.canUsePublicCatalog || "default" !in profiles) return false
    val health = optionalRead {
        GatewayHealth.parse(request(MaintenanceRoute.Version.requestPath(), target = "default"))
    }
    return health?.running == true && health.allowsUpdate && catalog.canUsePublicCatalog
}
