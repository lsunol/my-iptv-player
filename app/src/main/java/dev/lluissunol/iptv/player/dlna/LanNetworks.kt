package dev.lluissunol.iptv.player.dlna

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import java.net.Inet4Address

/** A network as seen by the picker; [handle] is the platform object. */
internal data class LanCandidate<T>(
    val handle: T,
    val isLan: Boolean,
    val isVpn: Boolean,
    val validated: Boolean,
    val active: Boolean,
    val ipv4: List<String>
)

internal fun interface LanNetworkSource {
    /** The Wi-Fi/Ethernet network to use, preferring the one that contains [targetIp]. */
    fun networkFor(targetIp: String?): Network?
}

/** Pure selection rule, unit-tested. */
internal object LanPicker {
    private fun sameSubnet24(a: String, b: String): Boolean {
        val x = a.split('.')
        val y = b.split('.')
        return x.size == 4 && y.size == 4 && x[0] == y[0] && x[1] == y[1] && x[2] == y[2]
    }

    /**
     * Only Wi-Fi/Ethernet. Ranking: shares the /24 with the target, is not a VPN,
     * is validated, is the active network. A LAN without internet is still valid.
     */
    fun <T> pick(candidates: List<LanCandidate<T>>, targetIp: String?): T? =
        candidates.filter { it.isLan }.maxWithOrNull(
            compareBy<LanCandidate<T>>(
                { c -> targetIp != null && c.ipv4.any { sameSubnet24(it, targetIp) } },
                { !it.isVpn },
                { it.validated },
                { it.active }
            )
        )?.handle
}

internal class AndroidLanNetworks(context: Context) : LanNetworkSource {
    private val app = context.applicationContext

    @Volatile
    private var lastLog: String? = null

    override fun networkFor(targetIp: String?): Network? {
        val cm = app.getSystemService(ConnectivityManager::class.java) ?: return null
        val active = cm.activeNetwork
        val candidates = cm.allNetworks.mapNotNull { n ->
            val caps = cm.getNetworkCapabilities(n) ?: return@mapNotNull null
            val addresses = cm.getLinkProperties(n)?.linkAddresses.orEmpty()
                .mapNotNull { (it.address as? Inet4Address)?.hostAddress }
            LanCandidate(
                handle = n,
                isLan = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET),
                isVpn = caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN),
                validated = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
                active = n == active,
                ipv4 = addresses
            )
        }
        val picked = LanPicker.pick(candidates, targetIp)
        // Called for every DLNA/Tizen request (the 2.5 s poll too): log only on a change.
        val line = "lan network: ${candidates.count { it.isLan }} LAN of ${candidates.size}, picked=${picked != null}"
        if (line != lastLog) {
            lastLog = line
            DlnaLog.info(line)
        }
        return picked
    }
}
