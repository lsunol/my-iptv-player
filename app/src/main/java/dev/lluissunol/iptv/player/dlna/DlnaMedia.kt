package dev.lluissunol.iptv.player.dlna

enum class DlnaKind { HLS, TS, MP4 }

/**
 * Format rules shared by Cast and DLNA. NOT VERIFIED on a real TV (the Samsung
 * QE55QN95A did not answer during the probe): the MIME candidates below are the
 * usual ones and are tried in order, preferring whatever `GetProtocolInfo`
 * advertises. A renderer answering 714 gets the next candidate.
 */
object DlnaMedia {
    /** Kind by URL path (query and fragment ignored); null when the extension is unknown. */
    fun classify(url: String): DlnaKind? {
        val path = url.substringBefore('#').substringBefore('?')
        return when {
            path.endsWith(".m3u8", ignoreCase = true) -> DlnaKind.HLS
            path.endsWith(".ts", ignoreCase = true) -> DlnaKind.TS
            path.endsWith(".mp4", ignoreCase = true) -> DlnaKind.MP4
            else -> null
        }
    }

    private fun defaults(kind: DlnaKind): List<String> = when (kind) {
        DlnaKind.HLS -> listOf("application/vnd.apple.mpegurl", "application/x-mpegURL")
        DlnaKind.TS -> listOf("video/mp2t", "video/mpeg")
        DlnaKind.MP4 -> listOf("video/mp4")
    }

    /** Candidates in order; those the sink advertises come first. */
    internal fun mimeCandidates(kind: DlnaKind, sinkMimes: Set<String>): List<String> {
        val all = defaults(kind)
        val advertised = all.filter { c -> sinkMimes.any { it.equals(c, ignoreCase = true) } }
        return advertised + all.filterNot { it in advertised }
    }

    fun protocolInfo(mime: String): String =
        "http-get:*:$mime:DLNA.ORG_OP=00;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000"

    /** MIME types from a `GetProtocolInfo` `Sink` value (comma-separated protocolInfo entries). */
    internal fun parseSinkMimes(sink: String): Set<String> =
        sink.split(',').mapNotNull { entry ->
            val parts = entry.trim().split(':')
            if (parts.size >= 3 && parts[0].equals("http-get", ignoreCase = true)) {
                parts[2].trim().ifEmpty { null }
            } else {
                null
            }
        }.toSet()
}
