package dev.lluissunol.iptv.player.dlna

import java.net.InetAddress

internal object LocalNetwork {
    private val IPV4 = Regex("""^\d{1,3}(\.\d{1,3}){3}$""")

    /**
     * True only for a literal private (site-local) or link-local IPv4 address.
     * Names are rejected on purpose: resolving one could leave the LAN, and the
     * TV receives the stream URL with its credentials.
     */
    fun isLocalIpv4(host: String?): Boolean {
        if (host == null || !IPV4.matches(host)) return false
        if (host.split('.').any { it.toInt() > 255 }) return false
        val addr = InetAddress.getByName(host) // literal: no DNS lookup
        return addr.isSiteLocalAddress || addr.isLinkLocalAddress
    }
}
