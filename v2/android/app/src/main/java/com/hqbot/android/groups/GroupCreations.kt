package com.hqbot.android.groups

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.hqbot.android.FieldCursors

/** A photo chosen for a group on this device must not become one shared with its members. */
internal class DraftPhoto(val data: String, val hosted: Boolean)

/** An unsent group. Null fields haven't been changed from the form's starting values. */
internal class GroupCreation {
    val cursors = FieldCursors()
    var name by mutableStateOf<String?>(null)
    var picked by mutableStateOf<List<String>?>(null)
    var initial: List<String>? = null
    var photo by mutableStateOf<DraftPhoto?>(null)
        private set

    fun choosePhoto(data: String?, hosted: Boolean) { photo = data?.let { DraftPhoto(it, hosted) } }
    fun picture(hosted: Boolean) = photo?.takeIf { it.hosted == hosted }?.data
    /** Returning to the first kind of group must not bring a discarded photo back. */
    fun settlePhoto(hosted: Boolean) { if (photo?.hosted != hosted) photo = null }
    override fun toString() = "Group draft"
}

/** In memory only. The view model clears it when the account changes. */
internal class GroupCreations {
    private val drafts = mutableMapOf<Pair<String, String>, GroupCreation>()
    fun find(account: String, profile: String) = drafts[account to profile]
    fun open(account: String, profile: String) = drafts.getOrPut(account to profile) { GroupCreation() }
    fun remove(account: String, profile: String, draft: GroupCreation) {
        if (drafts[account to profile] === draft) drafts.remove(account to profile)
    }
    fun forget(profile: String) { drafts.keys.removeAll { it.second == profile } }
    fun clear() = drafts.clear()
}
