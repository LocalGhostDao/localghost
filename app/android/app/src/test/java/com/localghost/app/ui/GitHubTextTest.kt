package com.localghost.app.ui

import org.junit.Assert.assertEquals
import org.junit.Test

class GitHubTextTest {
    private val now = 1_800_000_000L

    @Test fun theLine() {
        assertEquals("the box did not answer", GitHubText.line(null, now))
        assertEquals("not linked · what you committed each day, as memories", GitHubText.line(GitHubState("", 0, 0, ""), now))
        assertEquals("ada · not read yet", GitHubText.line(GitHubState("ada", 0, 0, ""), now))
        assertEquals("ada · 1 memory · read just now", GitHubText.line(GitHubState("ada", 1, now - 5, ""), now))
        assertEquals("ada · 12 memories · read 3 hours ago · GitHub answered HTTP 500", GitHubText.line(GitHubState("ada", 12, now - 3 * 3600, "GitHub answered HTTP 500"), now))
    }
}
