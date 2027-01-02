package com.hqbot.android.services

import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class ComposioKeyKindTest {
    @Test fun onlyTheStartOfAKeySaysItIsAnotherKind() {
        for (key in listOf("ck_example_only", "uak_example_only", "oak_example_only")) assertTrue(otherComposioKey(key))
        for (key in listOf("ak_example_only", "EXAMPLE_ONLY_ck_")) assertFalse(otherComposioKey(key))
    }

    @Test fun setupNamesTheKeyHQNeedsAndChangesNothing() = runBlocking {
        val api = ServiceStub()
        api.reply = { obj("profiles" to listOf(obj("name" to "default")), "install_id" to "workshop") }
        val access = ComposioAccess(ServiceGateway({ api }, "garden"))
        val state = access.snapshot()
        try {
            access.verify(state, "ck_example_only")
            fail("Expected the key to be refused")
        } catch (e: ServiceProblem) {
            assertEquals(PROJECT_KEY_HELP, e.words)
        }
        assertFalse(access.linked(state))
        assertTrue(api.calls.all { it.operation == "profiles.list" })
    }
}
