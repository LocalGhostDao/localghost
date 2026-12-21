package com.localghost.app.ui

/** What the box says of the person's Anchor Terminal account: whose, whether it holds a key, how
 *  many memories came from there, and how the last reading went ("" for well). Never the key.
 *  Pure, so the tests read it; BoxClient fills it. */
data class AnchorState(val user: String, val hasKey: Boolean, val memories: Int, val at: Long,
                       val showcase: String, val room: String, val decisions: Int, val leftOut: Int)

/** The section's words (pure, for the tests). */
object AnchorText {
    const val WHAT = "your public showcase needs no key: the box reads it every six hours, so anchorterminal.com sees the box's address. " +
        "An invite code (made on your showcase page there) lets the box read what you decided and why as well. The key it becomes could also write there; the box only reads."

    fun line(st: AnchorState?, now: Long): String {
        if (st == null) return "the box did not answer"
        if (st.user.isEmpty()) return "not linked · what you work on and how, from your showcase, as memories"
        if (st.at == 0L) return "${st.user} · not read yet"
        val sb = StringBuilder(st.user).append(" · ")
        sb.append(if (st.memories == 1) "1 memory" else "${st.memories} memories")
        if (st.hasKey && st.room.isEmpty()) {
            sb.append(" · ").append(if (st.decisions == 1) "1 decision" else "${st.decisions} decisions")
            if (st.leftOut > 0) sb.append(" (${st.leftOut} about your machines left there)")
        }
        sb.append(" · read ").append(ago(now - st.at))
        if (st.showcase.isNotEmpty()) sb.append(" · the showcase: ").append(st.showcase)
        if (st.room.isNotEmpty()) sb.append(" · the room: ").append(st.room)
        return sb.toString()
    }

    internal fun ago(s: Long): String = when {
        s < 120 -> "just now"
        s < 7200 -> "${s / 60} minutes ago"
        s < 48 * 3600 -> "${s / 3600} hours ago"
        else -> "${s / 86400} days ago"
    }
}
