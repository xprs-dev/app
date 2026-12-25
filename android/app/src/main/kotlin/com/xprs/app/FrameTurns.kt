package com.xprs.app

/**
 * Who has the air next, and whether the window must stay open for them.
 *
 * The one advertising set shows one frame at a time. A frame that had just
 * been registered used to be shown at once, whatever was there: the four parts
 * of a private message are registered within milliseconds, so each replaced
 * the one before it and only the last was ever transmitted. The others then
 * waited for a turn in the rotation behind everything registered for two
 * minutes (Reticulum, history asks, repeats). Measured on TANK2 on 2026-12-25,
 * Bluetooth only, an independent listener beside it: 0 of 7 private messages
 * of four parts complete, part four alone heard each time.
 *
 * So a frame that has not been on the air yet is FRESH, and:
 *   - it gets one whole turn of its own, in the order it came;
 *   - what a person said ([MAIL]) goes before traffic, traffic before presence;
 *   - presence keeps its guaranteed share ([RotationCursor]);
 *   - the window is opened again while mail waits, up to [maxMailMs] in a
 *     minute, because the radio is deaf while it talks.
 * When nothing is fresh, the rotation is what it was.
 *
 * Pure, so the rules have a test (FrameTurnsTest). Not thread-safe: every
 * caller runs on the BLE worker thread.
 */
internal class FrameTurns(private val presenceEvery: Int) {
    companion object {
        const val PRESENCE = 0
        const val TRAFFIC = 1
        const val MAIL = 2
    }

    private val rank = LinkedHashMap<String, Int>()
    private val fresh = arrayOf(ArrayDeque<String>(), ArrayDeque(), ArrayDeque())
    private val cursor = RotationCursor(presenceEvery)
    private var sincePresence = 0

    /** [key] has new bytes to show. */
    fun offer(key: String, r: Int) {
        val was = rank.put(key, r)
        if (was != null) fresh[was].remove(key)
        fresh[r].addLast(key)
    }

    fun isFresh(key: String): Boolean = rank[key]?.let { key in fresh[it] } ?: false

    /** An unshown frame moves aside: the name is wanted for a newer one. */
    fun rename(from: String, to: String) {
        val r = rank.remove(from) ?: return
        rank[to] = r
        val i = fresh[r].indexOf(from)
        if (i >= 0) fresh[r][i] = to
    }

    fun drop(key: String) {
        val r = rank.remove(key) ?: return
        fresh[r].remove(key)
    }

    fun clear() {
        rank.clear()
        fresh.forEach { it.clear() }
        cursor.reset()
        sincePresence = 0
    }

    /** Mail that has not been on the air yet. */
    val mailWaiting: Int get() = fresh[MAIL].size

    /** The frame for the next turn, or null with nothing registered. */
    fun next(): String? {
        val hasPresence = rank.any { it.value == PRESENCE }
        if (!(hasPresence && sincePresence >= presenceEvery - 1)) {
            for (r in intArrayOf(MAIL, TRAFFIC)) {
                val k = fresh[r].removeFirstOrNull() ?: continue
                sincePresence++
                return k
            }
        } else if (fresh[MAIL].isNotEmpty() || fresh[TRAFFIC].isNotEmpty()) {
            sincePresence = 0
            val k = fresh[PRESENCE].removeFirstOrNull()
                ?: cursor.next(emptyList(), rank.filterValues { it == PRESENCE }.keys.toList())
            if (k != null) return k
        }
        val k = cursor.next(
            rank.filterValues { it != PRESENCE }.keys.toList(),
            rank.filterValues { it == PRESENCE }.keys.toList(),
        ) ?: return null
        val r = rank[k] ?: PRESENCE
        fresh[r].remove(k)
        sincePresence = if (r == PRESENCE) 0 else sincePresence + 1
        return k
    }
}

/**
 * How long the window may be held open for mail: [maxMs] in any [perMs]. The
 * radio cannot listen while it talks, so a person sending a long letter is
 * heard, and a phone relaying a busy room does not go deaf.
 */
internal class AirBudget(var maxMs: Long, private val perMs: Long = 60_000L) {
    private val spent = ArrayDeque<Pair<Long, Long>>() // when, how long

    fun left(now: Long): Long {
        while (spent.isNotEmpty() && now - spent.first().first >= perMs) spent.removeFirst()
        return maxMs - spent.sumOf { it.second }
    }

    fun spend(now: Long, ms: Long) {
        spent.addLast(now to ms)
    }
}
