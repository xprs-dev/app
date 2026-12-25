package com.xprs.app

import com.xprs.app.FrameTurns.Companion.MAIL
import com.xprs.app.FrameTurns.Companion.PRESENCE
import com.xprs.app.FrameTurns.Companion.TRAFFIC
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The bench of 2026-12-25, reduced: see [FrameTurns]. */
class FrameTurnsTest {
    private fun busy(): FrameTurns {
        val t = FrameTurns(4)
        t.offer("beacon", PRESENCE)
        for (i in 1..30) t.offer("traffic$i", TRAFFIC)
        repeat(60) { t.next() } // all of them old by now
        return t
    }

    private fun turns(t: FrameTurns, n: Int) = (1..n).mapNotNull { t.next() }

    @Test
    fun `the parts of a letter each get a turn, in order, before all traffic`() {
        val t = busy()
        for (i in 31..40) t.offer("traffic$i", TRAFFIC)
        for (i in 1..4) t.offer("letter:$i", MAIL)
        assertEquals(4, t.mailWaiting)
        val said = turns(t, 6)
        assertEquals(listOf("letter:1", "letter:2", "letter:3", "letter:4"),
            said.filter { it.startsWith("letter") })
        assertEquals(0, t.mailWaiting)
    }

    @Test
    fun `presence keeps its share while a long letter goes out`() {
        val t = busy()
        for (i in 1..40) t.offer("letter:$i", MAIL)
        val said = turns(t, 40)
        assertTrue("beacon ${said.count { it == "beacon" }} of 40",
            said.count { it == "beacon" } in 8..12)
    }

    @Test
    fun `new traffic is shown before old traffic comes round again`() {
        val t = busy()
        t.offer("handshake", TRAFFIC)
        assertTrue("handshake" in turns(t, 2))
    }

    @Test
    fun `a newer frame of the same name does not swallow the unshown one`() {
        val t = busy()
        t.offer("like:X1ABCD", MAIL)
        assertTrue(t.isFresh("like:X1ABCD"))
        t.rename("like:X1ABCD", "like:X1ABCD~1")
        t.offer("like:X1ABCD", MAIL)
        assertEquals(listOf("like:X1ABCD~1", "like:X1ABCD"),
            turns(t, 3).filter { it.startsWith("like") })
        assertFalse(t.isFresh("like:X1ABCD"))
    }

    @Test
    fun `with nothing new the rotation goes on, and every frame airs`() {
        val t = busy()
        assertEquals(31, turns(t, 200).toSet().size)
    }

    @Test
    fun `dropped and empty`() {
        val t = FrameTurns(4)
        assertNull(t.next())
        t.offer("a", MAIL)
        t.drop("a")
        assertNull(t.next())
        t.offer("a", TRAFFIC); t.clear()
        assertNull(t.next())
    }

    @Test
    fun `the air held for mail is bounded in any minute`() {
        val b = AirBudget(20_000)
        b.spend(0, 12_000); b.spend(15_000, 8_000)
        assertEquals(0, b.left(30_000))
        assertEquals(12_000, b.left(60_000))
        assertEquals(20_000, b.left(80_000))
    }
}
