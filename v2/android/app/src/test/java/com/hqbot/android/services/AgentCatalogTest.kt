package com.hqbot.android.services

import com.hqbot.android.GatewayError
import com.hqbot.android.HqApi
import kotlinx.coroutines.test.runTest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class AgentCatalogTest {
    private class Fixture(override val demo: Boolean = false) : HqApi {
        override val accountId = "studio"
        override val profile = "ivy"
        override var profiles = listOf("default", profile)
        override var readOnly = false
        val entry = obj("name" to "garden", "title" to "Garden Guide", "maintainer" to "Orchard",
            "tier" to "verified", "bundled" to true, "version" to "1.2", "sha" to "a".repeat(40),
            "skills" to listOf(obj("name" to "Planting")), "playbooks" to listOf(obj("title" to "Seeds")),
            "starters" to listOf(obj("label" to "Plan", "prompt" to "When can I start my peas?")),
            "toolsets" to listOf("web"), "tags" to listOf("outdoors"),
            "connectors" to listOf(obj("slug" to "calendar", "required" to false)),
            "envRequires" to listOf(obj("name" to "GARDEN_KEY", "value" to "hidden-fixture", "required" to true)),
            "mcpServers" to listOf(obj("name" to "Nursery", "command" to "example", "args" to listOf("a b"),
                "headers" to obj("token" to "hidden-fixture"))),
            "plugins" to listOf(obj("name" to "Beds")), "routines" to listOf(obj("name" to "Forecast", "schedule" to "0 8 * * 5")))
        val response = obj("installed" to listOf(obj("id" to "garden", "name" to "garden"),
            obj("id" to "garden", "name" to "garden-2")), "entries" to listOf(entry),
            "model_key" to obj("name" to "hidden-fixture"))
        var status = 0
        var result = obj("name" to "garden-3")
        val writes = mutableListOf<JSONObject>()
        val gateway = ServiceGateway({ this }, profile, if (demo) FictionalServices(profiles, profile, DemoAgents()) else null)

        override suspend fun request(path: String, method: String, body: JSONObject?, profile: String): JSONObject {
            check(!demo)
            assertEquals("/api/profiles/catalog", path)
            assertEquals(this.profile, profile)
            if (method == "POST") {
                writes.add(requireNotNull(body))
                return result
            }
            assertEquals("GET", method)
            assertNull(body)
            if (status != 0) throw GatewayError(code = status)
            return response
        }
        override suspend fun rpc(method: String, params: JSONObject): JSONObject = error("RPC")
        override suspend fun download(path: String, profile: String): ByteArray = error("Download")
        override suspend fun upload(path: String, name: String, bytes: ByteArray, profile: String): JSONObject = error("Upload")
    }

    private suspend fun blocked(block: suspend () -> Unit) {
        try { block(); fail("Expected the operation to be blocked") } catch (_: ServiceProblem) { }
    }

    @Test fun parsesDiscoveryAndSendsOnlyTheReviewedRelease() = runTest {
        val api = Fixture()
        val catalog = api.gateway.agents()
        val entry = catalog.entries.single()
        assertFalse(catalog.toString().contains("hidden-fixture"))
        assertEquals(listOf("MCP servers start switched off.", "Nursery\n[\"example\",\"a b\"]\ntoken"), entry.serverReview)
        assertEquals("Orchard · Verified", entry.author)
        assertEquals(listOf("Planting", "Seeds"), entry.skills.map { it.title })
        assertEquals(4, entry.requirements.size)
        assertEquals("0 8 * * 5", entry.routines.single().status)
        assertEquals("/hermes-agent/docs/api/agent-art/garden.webp", entry.art)
        assertEquals("https://hermesagent.com/marketplace/agents/garden", entry.website)
        assertTrue(entry.matchesQuery("peas web seeds outdoors @garden-2", catalog.copies(entry.id)))
        assertFalse(entry.matchesQuery("orchard missing", emptyList()))
        val handle = catalog.suggested(entry.id, api.profiles)
        assertEquals("garden-3", handle)
        assertTrue(api.writes.isEmpty())
        api.gateway.createAgent(catalog, entry, handle)
        val body = api.writes.single()
        assertEquals(setOf("id", "name", "expected_version", "expected_sha"), body.namesList().toSet())
        assertEquals("garden", body.raw("id"))
        assertEquals(handle, body.raw("name"))
        assertEquals("1.2", body.raw("expected_version"))
        assertEquals("a".repeat(40), body.raw("expected_sha"))
    }

    @Test fun pluginsUseTheGatewayDefaultOnlyForOmittedFlagsAndShowTheSameRevisionAtConfirmation() = runTest {
        val api = Fixture()
        val ref = "a".repeat(40)
        suspend fun checkPlugin(fields: JSONObject, status: String, pin: String, complete: Boolean) {
            fields.put("name", "studio-samples")
            api.entry.put("plugins", JSONArray().put(fields))
            val catalog = api.gateway.agents()
            val agent = catalog.entries.single()
            val note = agent.requirements.single { it.title == "studio-samples" }
            assertEquals("Plugin · $status", note.status)
            assertEquals(pin, note.detail)
            assertEquals(listOf("studio-samples · Plugin · $status" + if (pin.isEmpty()) "" else "\n$pin"), agent.pluginReview)
            assertEquals(complete, catalog.canAdd(agent))
            if (!complete) blocked { api.gateway.createAgent(catalog, agent, "garden-3") }
        }
        checkPlugin(obj("ref" to ref), "Required", ref, true)
        checkPlugin(obj("ref" to ref, "required" to true), "Required", ref, true)
        checkPlugin(obj("ref" to ref, "required" to false), "Optional", ref, true)
        checkPlugin(obj(), "Optional", "", true)
        checkPlugin(obj("ref" to "r1"), "Requirement unknown", "", false)
        checkPlugin(obj("ref" to ref).put("required", JSONObject.NULL), "Requirement unknown", ref, false)
        checkPlugin(obj("ref" to "r1", "required" to false), "Optional", "", false)
        checkPlugin(obj("ref" to ref, "required" to "false"), "Requirement unknown", ref, false)
        assertTrue(api.writes.isEmpty())
    }

    @Test fun incompleteOrUnpinnedReleasesCannotBeAdded() = runTest {
        val api = Fixture()
        suspend fun reject() {
            val catalog = api.gateway.agents()
            blocked { api.gateway.createAgent(catalog, catalog.entries.single(), "garden-3") }
        }
        api.entry.remove("version")
        reject()
        api.entry.put("version", "1.2").put("sha", "").put("bundled", false)
        reject()
        api.entry.put("bundled", true).put("sha", "abc")
        reject()
        api.entry.put("sha", "").put("mcpServers", JSONArray().put(obj("name" to "Missing")))
        reject()
        api.entry.put("mcpServers", JSONArray().put(obj("name" to "Unsafe", "url" to "https://user:secret@example.com")))
        reject()
        assertTrue(api.writes.isEmpty())
    }

    @Test fun bundledCopiesOmitEmptyShaAndMissingOrDifferentReceiptsNeverCountAsSuccess() = runTest {
        val api = Fixture()
        api.entry.put("sha", "")
        val catalog = api.gateway.agents()
        for (receipt in listOf(obj(), obj("name" to "ivy"), obj("name" to "garden-3", "ok" to false))) {
            api.result = receipt
            blocked { api.gateway.createAgent(catalog, catalog.entries.single(), "garden-3") }
        }
        assertEquals(3, api.writes.size)
        for (body in api.writes) assertEquals(setOf("id", "name", "expected_version"), body.namesList().toSet())
    }

    @Test fun invalidHandlesChangedAccessAndNewCollisionsCannotPost() = runTest {
        val api = Fixture()
        val catalog = api.gateway.agents()
        val entry = catalog.entries.single()
        for (name in listOf("all", "catalog", "active", "sessions", "import", "test")) {
            assertEquals("$name-3", catalog.suggested(name, listOf("$name-2".uppercase())))
            blocked { api.gateway.createAgent(catalog, entry, name) }
        }
        for (name in listOf("", "ivy", "garden-2", "default", "../garden", "a".repeat(65), "Garden")) {
            blocked { api.gateway.createAgent(catalog, entry, name) }
        }
        api.readOnly = true
        blocked { api.gateway.createAgent(catalog, entry, "garden-3") }
        api.readOnly = false
        api.profiles += "GARDEN-3"
        blocked { api.gateway.createAgent(catalog, entry, "garden-3") }
        api.profiles = listOf("default")
        blocked { api.gateway.createAgent(catalog, entry, "garden-4") }
        assertTrue(api.writes.isEmpty())
    }

    @Test fun olderGatewaysCanOnlyBrowseThePublicFeedAndAccessFailuresStayLocal() = runTest {
        val api = Fixture()
        api.entry.put("avatarPath", "https://example.test/not-allowed.webp").put("bundled", false)
        for (path in listOf("/other", "//example.test", "/hermes-agent/docs/api/agent-art/../garden.webp",
            "/hermes-agent/docs/api/agents.json?profile=ivy")) assertFalse(agentPublisherPath(path))
        assertTrue(agentPublisherPath("/hermes-agent/docs/api/agent-art/garden.webp"))
        assertTrue(agentPublisherPath("/hermes-agent/docs/api/agents.json"))
        api.response.remove("entries")
        for (status in listOf(0, 404, 405)) {
            api.status = status
            val catalog = api.gateway.agents { JSONArray().put(api.entry).put(obj("name" to "../secret")) }
            assertTrue(catalog.publicOnly)
            assertNull(catalog.entries.single().art)
            assertEquals(if (status == 0) 2 else 0, catalog.installed.size)
            blocked { api.gateway.createAgent(catalog, catalog.entries.single(), "garden-3") }
        }
        assertTrue(api.writes.isEmpty())
        for (status in listOf(401, 403, 500)) {
            api.status = status
            try {
                api.gateway.agents { error("Do not contact the publisher") }
                fail()
            } catch (error: GatewayError) { assertEquals(status, error.code) }
        }
    }

    @Test fun demoCreatesAnotherSeparateCopyWithoutANetwork() = runTest {
        val api = Fixture(true)
        val catalog = api.gateway.agents()
        val agent = catalog.entries.first()
        api.gateway.createAgent(catalog, agent, "weekends")
        assertEquals("weekends", api.gateway.agents().copies(agent.id).single().name)
        assertTrue(api.writes.isEmpty())
    }
}
