package com.localghost.app.ui

import org.junit.Assert.assertEquals
import org.junit.Test

class AnchorTextTest {
    private val now = 1_800_000_000L
    private fun st(user: String = "ada", key: Boolean = false, n: Int = 12, at: Long = now - 3 * 3600, showcase: String = "", room: String = "", d: Int = 0, left: Int = 0) =
        AnchorState(user, key, n, at, showcase, room, d, left)

    @Test fun theLine() {
        assertEquals("the box did not answer", AnchorText.line(null, now))
        assertEquals("not linked · what you work on and how, from your showcase, as memories", AnchorText.line(st(user = ""), now))
        assertEquals("ada · not read yet", AnchorText.line(st(at = 0), now))
        assertEquals("ada · 12 memories · read 3 hours ago", AnchorText.line(st(), now))
        assertEquals("ada · 1 memory · read just now", AnchorText.line(st(n = 1, at = now), now))
        assertEquals("ada · 60 memories · 65 decisions (9 about your machines left there) · read 3 hours ago",
            AnchorText.line(st(key = true, n = 60, d = 65, left = 9), now))
        assertEquals("ada · 60 memories · read 3 hours ago · the room: the key was refused",
            AnchorText.line(st(key = true, n = 60, d = 65, room = "the key was refused"), now))
    }
}
