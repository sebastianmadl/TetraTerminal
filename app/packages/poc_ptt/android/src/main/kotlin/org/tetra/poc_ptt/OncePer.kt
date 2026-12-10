package org.tetra.poc_ptt

/**
 * Lets one thing through per [windowMs]: the PDC680 reports a long press of
 * its SOS key twice, through the call app and as a key event, a few
 * milliseconds apart, and it must switch SOS only once.
 */
class OncePer(private val windowMs: Long, private val clock: () -> Long) {
    private var last: Long? = null

    @Synchronized fun take(): Boolean {
        val now = clock()
        val prev = last
        if (prev != null && now - prev < windowMs) return false
        last = now
        return true
    }
}
