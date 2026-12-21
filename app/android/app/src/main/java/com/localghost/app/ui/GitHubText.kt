package com.localghost.app.ui

/** What the box says of the person's public commits: whose, how many memories came of them, and
 *  how the last reading went ([why], "" for well). Pure, so the tests read it; BoxClient fills it. */
data class GitHubState(val user: String, val memories: Int, val at: Long, val why: String)

/** The section's words (pure, for the tests). */
object GitHubText {
    const val WHAT = "public repositories only, and no key: the box asks GitHub every six hours for the commits under your name, " +
        "so GitHub sees the box's address beside it. What you committed each day becomes a memory and part of that day's story."

    fun line(st: GitHubState?, now: Long): String {
        if (st == null) return "the box did not answer"
        if (st.user.isEmpty()) return "not linked · what you committed each day, as memories"
        if (st.at == 0L) return "${st.user} · not read yet"
        val n = if (st.memories == 1) "1 memory" else "${st.memories} memories"
        return "${st.user} · $n · read ${AnchorText.ago(now - st.at)}" + if (st.why.isEmpty()) "" else " · ${st.why}"
    }
}
