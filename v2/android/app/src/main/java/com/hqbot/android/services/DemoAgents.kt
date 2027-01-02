package com.hqbot.android.services

import org.json.JSONObject

/** Shared by the sample workspace’s Bots, including across tab changes. */
internal class DemoAgents {
    private val copies = mutableMapOf("herald" to "morning-edition")

    private fun listing(id: String, title: String, category: String, description: String, skill: String,
                        prompt: String, tier: String = "official") =
        obj("name" to id, "title" to title, "category" to category, "description" to description,
            "maintainer" to "Orchard Studio", "tier" to tier, "version" to "1.0.0", "bundled" to true,
            "instructions" to "Ask what matters most, then share a short draft for review.",
            "skills" to listOf(obj("name" to skill)), "toolsets" to listOf("file", "memory", "skills"),
            "starters" to listOf(obj("label" to "Start a project", "prompt" to prompt)))

    private val entries = listOf(
        listing("trail-guide", "Trail Guide", "Travel", "Plan a day hike around the weather, daylight and your pace.",
            "Route planning", "Plan a two-hour walk around Juniper Lake with a lunch stop.")
            .put("connectors", org.json.JSONArray().put(obj("name" to "Garden Calendar", "required" to false)))
            .put("routines", org.json.JSONArray().put(obj("name" to "Weekend outlook", "schedule" to "0 8 * * 5", "deliver" to "inbox"))),
        listing("morning-edition", "Morning Edition", "Research", "Turn a stack of field notes into a morning briefing.",
            "Summarize sources", "What did the nursery team learn this week?", "verified"),
        listing("color-scout", "Color Scout", "Design", "Build a palette from a photo and check the contrast.",
            "Palette design", "Find three colors for the orchard signs.", "community"),
        listing("story-room", "Story Room", "Writing", "Map out a character’s next move and shape a scene.",
            "Story editing", "Help me outline a mystery set in a greenhouse."),
        listing("seed-library", "Seed Library", "Garden", "Organize seed packets by planting date.",
            "Planting calendar", "When can I start the snap peas?", "verified"),
        listing("study-buddy", "Study Buddy", "Learning", "Practice a tricky subject with short quizzes.",
            "Practice questions", "Quiz me on the water cycle.", "community")
    )

    fun move(old: String, new: String?) {
        val id = copies.remove(old) ?: return
        if (new != null) copies[new] = id
    }

    fun request(method: String, body: JSONObject): JSONObject {
        if (method == "GET") return obj("entries" to entries, "installed" to copies.map { (handle, id) ->
            obj("id" to id, "name" to handle, "version" to "1.0.0")
        })
        val name = body.raw("name")
        val id = body.raw("id")
        insist(method == "POST" && name !in copies && entries.any { it.raw("name") == id } &&
            body.namesList().toSet() == setOf("id", "name", "expected_version") && body.raw("expected_version") == "1.0.0")
        copies[name] = id
        return obj("name" to name)
    }
}
