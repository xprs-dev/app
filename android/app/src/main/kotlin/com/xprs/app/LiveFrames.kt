package com.xprs.app

/**
 * Which packets keep the air to themselves while somebody plays live.
 *
 * Outside a live exchange every registered frame takes turns for as long as
 * it is registered (two minutes), inside a window of five seconds a minute:
 * a packet said now shares its few seconds with everything said before it.
 * In a live exchange (lib/services/live_radio.dart) what counts is the packet
 * of this moment, so while one is young only the young ones take turns, and
 * the window opens again as long as there is one. Then everything is as
 * before: the age bounds the cost, whatever the page does.
 */
internal object LiveFrames {
    /** How long a packet stays on the air in a live exchange. */
    const val FRESH_MS = 12_000L

    /** The keys that take turns now, of [keys] with the time each was
     *  registered: the young ones in a live exchange, else all of them. */
    fun turns(keys: List<String>, bornAt: (String) -> Long, now: Long, live: Boolean): List<String> {
        if (!live) return keys
        val young = keys.filter { now - bornAt(it) < FRESH_MS }
        return if (young.isEmpty()) keys else young
    }

    /** Whether the window that just closed opens again at once. */
    fun again(bornAt: Collection<Long>, now: Long, live: Boolean): Boolean =
        live && bornAt.any { now - it < FRESH_MS }
}
