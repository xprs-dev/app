package com.xprs.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveFramesTest {
    private val born = mapOf("old" to 0L, "bet" to 100_000L, "race" to 95_000L)
    private val keys = born.keys.toList()

    @Test fun everybodyTakesTurnsOutsideALiveExchange() {
        assertEquals(keys, LiveFrames.turns(keys, { born[it]!! }, 101_000L, false))
        assertFalse(LiveFrames.again(born.values, 101_000L, false))
    }

    @Test fun theYoungOnesGoFirstInOne() {
        assertEquals(listOf("bet", "race"), LiveFrames.turns(keys, { born[it]!! }, 101_000L, true))
        assertEquals(listOf("bet"), LiveFrames.turns(keys, { born[it]!! }, 108_000L, true))
        assertTrue(LiveFrames.again(born.values, 108_000L, true))
    }

    @Test fun itEndsWithTheirAge() {
        assertEquals(keys, LiveFrames.turns(keys, { born[it]!! }, 112_000L, true))
        assertFalse(LiveFrames.again(born.values, 112_000L, true))
    }
}
