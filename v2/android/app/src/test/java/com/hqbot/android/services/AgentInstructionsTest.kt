package com.hqbot.android.services

import com.hqbot.android.GatewayError
import com.hqbot.android.ProfileTools
import com.hqbot.android.scopedParams
import java.io.File
import kotlinx.coroutines.test.runTest
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.asResponseBody
import okio.Buffer
import okio.ByteString.Companion.toByteString
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class AgentInstructionsTest {
    private val api = ServiceStub(profile = "garden")
    private var live = api
    private var connected = true
    private val gateway = ServiceGateway({ live }, api.profile, agentConnected = { connected })
    private val revision = "a".repeat(40)
    private val text = "# A garden journal\r\n\r\nKeep the gardener’s notes. 🌱\r\n"
    private val entry = obj("name" to "plant-guide", "title" to "Plant Guide", "tier" to "community",
        "version" to "1.2.3", "bundled" to true, "toolsets" to listOf("web"),
        "description" to "Help with a garden.", "instructions" to "Untrusted listing excerpt",
        "url" to "https://unrelated.example.test/", "skills" to listOf(obj("name" to "Plants")))
    private val installed = obj("installed" to emptyList<String>())
    private val pin = obj("tier" to "community", "version" to "1.2.3")
    private val manifest = obj("revision" to revision, "agents" to obj("plant-guide" to pin))
    private var reply = obj("name" to "flowers", "ok" to true, "soul_written" to true)
    private var status = obj("gateway_running" to true, "can_update_hermes" to true)
    private val requests = mutableListOf<Request>()

    init {
        api.reply = {
            when (it.operation) {
                AGENT_CATALOG -> { assertEquals("GET", it.method); installed }
                "/api/status" -> { assertEquals("default", it.target); assertEquals("GET", it.method); status }
                "profiles.create" -> reply
                else -> error("Unexpected gateway operation")
            }
        }
    }

    private suspend fun published(
        bytes: ByteArray = text.toByteArray(), source: ServiceGateway = gateway,
    ): AgentCatalog {
        pin.put("sha256", bytes.toByteString().sha256().hex())
        return source.agents({ manifest }) { JSONArray().put(entry) }
    }

    // Intercept the complete request in memory. Never send anything to the publisher.
    private fun publisher(bytes: ByteArray = text.toByteArray(), code: Int = 200, onRead: () -> Unit = {}) =
        OkHttpClient.Builder().addInterceptor { chain ->
            requests.add(chain.request())
            onRead()
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(code).message("Fixture")
                .header("Location", "https://unrelated.example.test/")
                .body(Buffer().write(bytes).asResponseBody(contentLength = -1)).build()
        }.build()

    private suspend fun review(catalog: AgentCatalog, name: String = "flowers", client: OkHttpClient = publisher()) =
        AgentInstructionReview.load(catalog, catalog.entries.single(), name, client)

    @Test fun shippedPinsMatchTheSharedManifestAndAllItsBundledListings() {
        val asset = File("src/main/assets/agentInstructions.json").readBytes()
        val source = File("../../src/shared/agentInstructions.json")
        if (source.exists()) assertArrayEquals(source.readBytes(), asset)
        val pins = JSONObject(asset.decodeToString())
        val agents = pins.getJSONObject("agents")
        assertTrue(agents.length() > 0)
        for (id in agents.namesList()) {
            val row = agents.getJSONObject(id)
            assertNotNull(AgentInstructionPin.match(pins, obj("name" to id, "tier" to row.getString("tier"),
                "version" to row.getString("version"), "bundled" to true)))
        }
    }

    @Test fun onlyDeliberateReviewReadsThePinnedFileAndApprovalCreatesOneSeparateBot() = runTest {
        val tools = ProfileTools(api) { assertEquals("garden", it); api }
        val service = ServiceGateway({ tools }, api.profile, agentConnected = { connected })
        val catalog = published(source = service)
        val agent = catalog.entries.single()
        assertTrue(catalog.canAddInstructions(agent))
        assertFalse(catalog.canAdd(agent))
        assertTrue(requests.isEmpty())
        refused { service.createAgent(catalog, agent, "flowers") }
        val approval = review(catalog)
        assertEquals(text, approval.soul)
        val request = requests.single()
        assertEquals("GET", request.method)
        assertEquals("https://raw.githubusercontent.com/NousResearch/hermes-agent/$revision/agent-catalog/bundled/plant-guide/SOUL.md",
            request.url.toString())
        assertEquals(setOf("Accept", "Accept-Encoding"), request.headers.names())
        assertEquals(1, api.calls.size)
        reply.put("warnings", JSONArray().put("Private gateway detail"))
        assertTrue(service.createInstructionBot(approval))
        refused { service.createInstructionBot(approval) }
        refused { service.rpc("profiles.create", obj("name" to "flowers")) }
        assertEquals(listOf(AGENT_CATALOG, "profiles.create"), api.calls.map { it.operation })
        val payload = scopedParams("garden", "profiles.create", api.calls.last().body!!)
        assertEquals(setOf("name", "description", "soul", "no_skills", "no_alias", "mirror_credentials", "share_auth"),
            payload.namesList().toSet())
        assertEquals("flowers", payload.opt("name"))
        assertEquals(entry.opt("description"), payload.opt("description"))
        assertEquals(approval.soul, payload.opt("soul"))
        for (key in listOf("no_skills", "no_alias")) assertEquals(true, payload.opt(key))
        for (key in listOf("mirror_credentials", "share_auth")) assertEquals(false, payload.opt(key))
        assertTrue(catalog.installed.isEmpty())
        assertEquals(1, requests.size)
    }

    @Test fun failClosedOnUnpinnedOrRecalledEntriesAndOnGatewayCatalogs() = runTest {
        for ((key, value) in listOf("name" to "other", "tier" to "Community", "version" to "1.2.4",
            "bundled" to false, "bundled" to "true", "repo" to "elsewhere", "sha" to "b".repeat(40),
            "subdir" to "fork", "published" to false, "repo" to false, "sha" to 3, "recalled" to "withdrawn", "recalled" to true, "locked" to true)) {
            val original = entry.opt(key)
            entry.put(key, value)
            val catalog = published()
            assertFalse(key, catalog.canAddInstructions(catalog.entries.single()))
            refused { review(catalog) }
            entry.put(key, original)
        }
        installed.put("installed", JSONArray().put(obj("id" to "plant-guide", "name" to "garden-2", "recalled" to true)))
        refused { review(published()) }
        installed.put("installed", JSONArray().put(obj("id" to "plant-guide", "recalled" to "withdrawn")))
        refused { review(published()) }
        installed.put("installed", JSONArray()).put("read_only", true)
        refused { review(published()) }
        installed.remove("read_only")
        manifest.put("revision", "../other")
        refused { review(published()) }
        manifest.put("revision", revision)
        installed.put("entries", JSONArray().put(entry))
        val full = gateway.agents({ error("Unexpected pin lookup") }) { error("Unexpected public lookup") }
        assertTrue(full.canAdd(full.entries.single()))
        refused { review(full) }
        assertTrue(requests.isEmpty())
        assertTrue(api.calls.all { it.method == "GET" })
    }

    @Test fun hashIsOverExactBytesAndEvenUnboundedResponsesStopAt64KiB() = runTest {
        val catalog = published()
        refused { review(catalog, client = publisher(text.replace("\r\n", "\n").toByteArray())) }
        refused { review(catalog, client = publisher(code = 302)) }
        val limit = "x".repeat(65536).toByteArray()
        assertEquals(65536, review(published(limit), client = publisher(limit)).soul.length)
        for (bytes in listOf(limit + 1.toByte(), byteArrayOf(-1), "  ".toByteArray(), "x\u0000".toByteArray())) {
            refused { review(published(bytes), client = publisher(bytes)) }
        }
        assertTrue(api.calls.all { it.method == "GET" })
    }

    @Test fun changedScopeAccessAndHandleBlockReviewAndSubmission() = runTest {
        val catalog = published()
        for (name in listOf("garden", "default", "catalog", "all", "../other", "Invalid")) refused { review(catalog, name) }
        api.readOnly = true
        refused { review(catalog) }
        api.readOnly = false
        connected = false
        refused { review(catalog) }
        assertTrue(requests.isEmpty())
        connected = true
        refused { review(catalog, client = publisher { connected = false }) }
        connected = true
        var approval = review(catalog)
        api.profiles += "FLOWERS"
        refused { gateway.createInstructionBot(approval) }
        api.profiles -= "FLOWERS"
        approval = review(catalog)
        api.readOnly = true
        refused { gateway.createInstructionBot(approval) }
        api.readOnly = false
        approval = review(catalog)
        live = ServiceStub(profile = "garden")
        refused { gateway.createInstructionBot(approval) }
        assertEquals(1, api.calls.size)
        assertTrue(live.calls.isEmpty())
    }

    @Test fun incompleteConflictingOrMissingReceiptsCannotBeRetried() = runTest {
        val catalog = published()
        for (bad in listOf(obj("name" to "flowers", "soul_written" to true),
            obj("ok" to true, "name" to "flowers"), obj("ok" to true, "soul_written" to true),
            obj("ok" to true, "name" to "wrong", "soul_written" to true),
            obj("ok" to true, "name" to "flowers", "soul_written" to "true"),
            obj("ok" to true, "name" to "flowers", "soul_written" to true, "error" to "failure"))) {
            reply = bad
            val approval = review(catalog)
            val before = api.calls.size
            refused { gateway.createInstructionBot(approval) }
            refused { gateway.createInstructionBot(approval) }
            assertEquals(before + 1, api.calls.size)
        }
        val approval = review(catalog)
        val before = api.calls.size
        api.reply = { throw GatewayError(code = 503) }
        refused { gateway.createInstructionBot(approval) }
        refused { gateway.createInstructionBot(approval) }
        assertEquals(before + 1, api.calls.size)
        assertTrue(catalog.installed.isEmpty())
    }

    @Test fun olderGatewaysOfferMaintenanceOnlyOnWritableRunningSupportedHermes() = runTest {
        val handler = api.reply
        api.reply = { if (it.operation == AGENT_CATALOG) throw GatewayError(code = 404) else handler(it) }
        val catalog = published()
        assertTrue(catalog.canAddInstructions(catalog.entries.single()))
        assertTrue(gateway.canReviewAgentUpdate(catalog))
        status.put("can_update_hermes", false)
        assertFalse(gateway.canReviewAgentUpdate(catalog))
        status.put("can_update_hermes", true).put("gateway_running", false)
        assertFalse(gateway.canReviewAgentUpdate(catalog))
        val before = api.calls.size
        connected = false
        assertFalse(gateway.canReviewAgentUpdate(catalog))
        connected = true
        api.readOnly = true
        assertFalse(gateway.canReviewAgentUpdate(catalog))
        assertEquals(before, api.calls.size)
        assertTrue(requests.isEmpty())
        assertTrue(api.calls.all { it.method == "GET" })
    }
}
