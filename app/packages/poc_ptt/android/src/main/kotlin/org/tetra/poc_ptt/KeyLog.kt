package org.tetra.poc_ptt

import java.util.Locale

/**
 * The last few keys and key reports, for "Last key seen" in the settings.
 * One entry alone cannot tell whether a key came as press and release or
 * only as a release, nor how far apart they were: the newest entry comes
 * first, one per line, each older one with how long before the newest it
 * came.
 */
class KeyLog(private val size: Int, private val clock: () -> Long) {
    private val entries = ArrayDeque<Pair<Long, String>>()

    @Synchronized fun add(text: String) {
        entries.addFirst(clock() to text)
        while (entries.size > size) entries.removeLast()
    }

    @Synchronized fun text(): String? {
        val newest = entries.firstOrNull()?.first ?: return null
        return entries.mapIndexed { i, (time, text) ->
            if (i == 0) text else "$text −${String.format(Locale.ROOT, "%.1f", (newest - time) / 1000.0)} s"
        }.joinToString("\n")
    }
}
