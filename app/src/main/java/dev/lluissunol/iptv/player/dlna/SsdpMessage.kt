package dev.lluissunol.iptv.player.dlna

/** A parsed SSDP search response (HTTP over UDP). */
internal data class SsdpResponse(val location: String, val st: String?, val usn: String?)

internal object SsdpMessage {
    const val MULTICAST_HOST = "239.255.255.250"
    const val PORT = 1900
    const val RENDERER_ST = "urn:schemas-upnp-org:device:MediaRenderer:1"
    private const val MAX_BYTES = 8 * 1024

    fun mSearch(st: String = RENDERER_ST, mx: Int = 2): String =
        "M-SEARCH * HTTP/1.1\r\n" +
            "HOST: $MULTICAST_HOST:$PORT\r\n" +
            "MAN: \"ssdp:discover\"\r\n" +
            "MX: $mx\r\n" +
            "ST: $st\r\n" +
            "USER-AGENT: Android UPnP/1.1 OpenIPTV\r\n\r\n"

    /**
     * Parses one datagram. Returns null for anything that is not a `200 OK`
     * search response with a `LOCATION`, or that is larger than 8 KB.
     * Header names are case-insensitive; CRLF and bare LF both work.
     */
    fun parseResponse(bytes: ByteArray, length: Int = bytes.size): SsdpResponse? {
        if (length <= 0 || length > MAX_BYTES) return null
        val lines = String(bytes, 0, length, Charsets.ISO_8859_1).split('\n')
        val status = lines.firstOrNull()?.trim() ?: return null
        if (!status.startsWith("HTTP/1.", ignoreCase = true) || !status.contains(" 200")) return null
        val headers = HashMap<String, String>()
        for (line in lines.drop(1)) {
            val idx = line.indexOf(':')
            if (idx <= 0) continue
            headers.putIfAbsent(line.substring(0, idx).trim().lowercase(), line.substring(idx + 1).trim())
        }
        val location = headers["location"]?.takeIf { it.startsWith("http://", ignoreCase = true) } ?: return null
        return SsdpResponse(location, headers["st"], headers["usn"])
    }
}
