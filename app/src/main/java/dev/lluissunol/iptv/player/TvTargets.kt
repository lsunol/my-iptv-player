package dev.lluissunol.iptv.player

import dev.lluissunol.iptv.player.dlna.DlnaKind
import dev.lluissunol.iptv.player.dlna.DlnaRenderer

/** A Cast route as the picker sees it. [handle] is the MediaRouter route, opaque to this file. */
internal data class CastCandidate(val id: String, val name: String, val ip: String?, val handle: Any? = null)

internal enum class TvProtocol { CAST, DLNA }

/**
 * One row in the "send to TV" list: a Cast route, a DLNA renderer, or one TV
 * reachable by both ([grouped]).
 */
internal data class TvEntry(val name: String, val cast: CastCandidate?, val dlna: DlnaRenderer?) {
    val grouped: Boolean get() = cast != null && dlna != null
    val key: String get() = "${cast?.id.orEmpty()}|${dlna?.id.orEmpty()}"
}

internal object TvTargets {
    private val WS = Regex("[ \\t\\n]+")
    private fun norm(s: String) = s.trim().lowercase().replace(WS, " ")

    /**
     * Joins the two lists. A Cast route and a DLNA renderer become one entry
     * only when the pairing is reliable: the same IP on both, or the same
     * non-empty name when that name is unique in each list and no IP
     * contradicts it. Anything else stays as two separate entries.
     */
    fun merge(cast: List<CastCandidate>, dlna: List<DlnaRenderer>): List<TvEntry> {
        val castByName = cast.groupBy { norm(it.name) }
        val dlnaByName = dlna.groupBy { norm(it.name) }
        val usedDlna = HashSet<String>()
        val out = ArrayList<TvEntry>()
        for (c in cast) {
            val byIp = c.ip?.let { ip -> dlna.singleOrNull { it.host == ip } }
            val byName = dlna.takeIf {
                val n = norm(c.name)
                n.isNotEmpty() && castByName[n]?.size == 1 && dlnaByName[n]?.size == 1
            }?.let { list -> list.first { norm(it.name) == norm(c.name) } }
                ?.takeIf { c.ip == null || it.host == c.ip }
            val match = byIp ?: byName
            if (match != null && usedDlna.add(match.id)) {
                out += TvEntry(c.name, c, match)
            } else {
                out += TvEntry(c.name, c, null)
            }
        }
        for (d in dlna) if (d.id !in usedDlna) out += TvEntry(d.name, null, d)
        return out.sortedBy { norm(it.name) }
    }

    /**
     * Protocol for a TV picked from the list, before any channel exists: Cast
     * when the TV offers it (the usual HLS/MP4 default), otherwise DLNA. The
     * channel opened next still decides what it can play.
     */
    fun protocolForBrowse(entry: TvEntry): TvProtocol? = when {
        entry.cast != null -> TvProtocol.CAST
        entry.dlna != null -> TvProtocol.DLNA
        else -> null
    }

    fun castable(kind: DlnaKind?) = kind == DlnaKind.HLS || kind == DlnaKind.MP4

    /**
     * Protocol to use for [entry] and a channel of [kind], or null when none
     * can play it. Cast is the default for HLS/MP4 and DLNA for raw `.ts`;
     * [preferDlna] (the "Try over DLNA" button) flips a grouped TV to DLNA.
     * There is never an automatic fallback.
     */
    fun protocolFor(entry: TvEntry, kind: DlnaKind?, preferDlna: Boolean = false): TvProtocol? {
        val castOk = entry.cast != null && castable(kind)
        val dlnaOk = entry.dlna != null && kind != null
        return when {
            castOk && dlnaOk -> if (preferDlna || kind == DlnaKind.TS) TvProtocol.DLNA else TvProtocol.CAST
            castOk -> TvProtocol.CAST
            dlnaOk -> TvProtocol.DLNA
            else -> null
        }
    }
}
