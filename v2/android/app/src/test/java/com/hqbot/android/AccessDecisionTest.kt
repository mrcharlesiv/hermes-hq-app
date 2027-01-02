package com.hqbot.android

import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test

class AccessDecisionTest {
    private fun prompt(type: String, rpc: String? = "studio", kind: String = "approval") = requireNotNull(
        Question.parse(obj("kind" to type, "prompt_id" to "paper", "execution_generation" to 3,
            "path" to "/fictional/printing".takeIf { type == "access" },
            "host" to "print.example.invalid".takeIf { type == "network" },
            "command" to "Inspect a sample", "prompt" to "Confirm", "question" to "Paper?",
            "choices" to JSONArray(listOf("once", "deny"))), "session", kind, rpc)
    )

    @Test fun sandboxPermissionNeedsAnExactTargetAndExplainsItsDuration() {
        for (kind in listOf("access", "network")) {
            val valid = prompt(kind)
            assertTrue(requireNotNull(valid.review).sandboxAccess)
            assertTrue(valid.explanation.contains("until the sandbox is turned off"))
            assertEquals("once", sidecarAnswer(valid, "once").getString("choice"))
            val missing = requireNotNull(Question.parse(obj("kind" to kind, "request_id" to "request",
                "command" to "Inspect a sample", "choices" to JSONArray(listOf("once", "deny"))),
                "session", "approval", "rpc"))
            assertEquals(listOf("deny"), missing.choices)
            assertThrows(GatewayError::class.java) { sidecarAnswer(missing, "once") }
            assertEquals("deny", sidecarAnswer(missing, "deny").getString("choice"))
        }
    }

    @Test fun onlyDirectAccessAndNetworkPromptsAcceptAReason() {
        assertEquals(AccessTarget.FOLDER, prompt("access").accessTarget)
        assertEquals(AccessTarget.WEBSITE, prompt("network").accessTarget)
        assertNull(prompt("access", rpc = null).accessTarget)
        assertNull(prompt("network", kind = "clarify").accessTarget)
        assertNull(prompt("other").accessTarget)
        assertNotEquals(prompt("access").context, prompt("network").context)
    }

    @Test fun reasonIsNeverSentWithPermissionOrOrdinaryDenials() {
        val access = prompt("access")
        assertEquals(1, sidecarAnswer(access, "once").length())
        assertThrows(GatewayError::class.java) { sidecarAnswer(access, "once", "paper") }
        for (q in listOf(prompt("command"), prompt("access", rpc = null), prompt("network", kind = "sudo"),
            prompt("other"), prompt("network", kind = "clarify"))) {
            assertThrows(GatewayError::class.java) { sidecarAnswer(q, "deny", "paper") }
        }
    }

    @Test fun emptyDenialsOmitTheOptionalField() {
        for (kind in listOf("network", "access")) {
            val q = prompt(kind)
            assertFalse(sidecarAnswer(q, "deny", "  \n ").has("reason"))
            val payload = sidecarAnswer(q, "deny", "  Only use the sample file.\n")
            assertEquals("deny", payload.getString("choice"))
            assertEquals("Only use the sample file.", payload.getString("reason"))
            assertEquals(2, payload.length())
        }
    }

    @Test fun capsWithoutSplittingSupplementaryCharacters() {
        val words = "🎨".repeat(500)
        assertEquals(words, denialReason(" " + words + "extra"))
        assertEquals(words, denialReason(words))
    }
}
