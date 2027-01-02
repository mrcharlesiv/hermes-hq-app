package com.hqbot.android.groups

import org.junit.Assert.*
import org.junit.Test

class GroupCreationTest {
    @Test fun draftsBelongToOneAccountAndBotAndAnOldFormCannotRemoveANewOne() {
        val drafts = GroupCreations()
        val first = drafts.open("studio", "ivy").apply { name = "Print room"; picked = listOf("ivy", "ink") }
        assertSame(first, drafts.open("studio", "ivy"))
        assertNull(drafts.find("gallery", "ivy"))
        assertNull(drafts.find("studio", "ink"))
        drafts.remove("studio", "ivy", first)
        val second = drafts.open("studio", "ivy")
        assertNull(second.name)
        drafts.remove("studio", "ivy", first)
        assertSame(second, drafts.find("studio", "ivy"))
    }

    @Test fun aPhotoForThisDeviceNeverBecomesASharedPhoto() {
        val draft = GroupCreation()
        draft.choosePhoto("sample-photo", hosted = true)
        assertEquals("sample-photo", draft.picture(hosted = true))
        assertNull(draft.picture(hosted = false))
        draft.settlePhoto(hosted = true)
        assertNotNull(draft.photo)
        draft.settlePhoto(hosted = false)
        assertNull(draft.picture(hosted = true))
    }
}
