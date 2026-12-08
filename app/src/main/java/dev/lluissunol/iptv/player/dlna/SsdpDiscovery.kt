package dev.lluissunol.iptv.player.dlna

import android.content.Context
import android.net.wifi.WifiManager
import dev.lluissunol.iptv.R
import dev.lluissunol.iptv.i18n.UiText
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.net.DatagramPacket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.MulticastSocket
import java.net.SocketTimeoutException

internal data class SsdpHit(val fromIp: String, val response: SsdpResponse)

internal interface DlnaDiscoverer {
    /** One search round (about 4 s). Throws [DlnaException] when there is no Wi-Fi/Ethernet. */
    suspend fun discover(): List<SsdpHit>
}

internal class DlnaException(val text: UiText) : Exception()

/**
 * SSDP over a socket bound to the Wi-Fi/Ethernet network, so the multicast
 * never leaves through mobile data. The multicast lock is held only while
 * searching and always released.
 */
internal class SsdpDiscovery(context: Context, private val lan: LanNetworkSource = AndroidLanNetworks(context)) : DlnaDiscoverer {
    private val app = context.applicationContext

    override suspend fun discover(): List<SsdpHit> = withContext(Dispatchers.IO) {
        val network = lan.networkFor(null) ?: throw DlnaException(UiText.of(R.string.dlna_error_no_wifi))
        val wifi = app.applicationContext.getSystemService(WifiManager::class.java)
        val lock = wifi?.createMulticastLock("open-iptv-ssdp")?.apply { setReferenceCounted(false) }
        lock?.acquire()
        val socket = MulticastSocket(null)
        try {
            socket.reuseAddress = true
            // Network.bindSocket(DatagramSocket) binds an unbound socket to the wildcard
            // address itself, and accepts an already bound one, so this order is valid.
            socket.bind(InetSocketAddress(0))
            network.bindSocket(socket)
            socket.timeToLive = 2
            socket.soTimeout = 400
            val payload = SsdpMessage.mSearch().toByteArray(Charsets.US_ASCII)
            val group = InetAddress.getByName(SsdpMessage.MULTICAST_HOST)
            val hits = LinkedHashMap<String, SsdpHit>()
            val buf = ByteArray(8 * 1024)
            val start = System.currentTimeMillis()
            var sent = 0
            while (System.currentTimeMillis() - start < SEARCH_MS) {
                currentCoroutineContext().ensureActive()
                if (sent < 3 && System.currentTimeMillis() - start >= sent * 600L) {
                    socket.send(DatagramPacket(payload, payload.size, group, SsdpMessage.PORT))
                    sent++
                }
                try {
                    val packet = DatagramPacket(buf, buf.size)
                    socket.receive(packet)
                    val parsed = SsdpMessage.parseResponse(packet.data, packet.length) ?: continue
                    val ip = packet.address?.hostAddress ?: continue
                    hits.putIfAbsent(parsed.location, SsdpHit(ip, parsed))
                } catch (_: SocketTimeoutException) {
                    // keep listening until the window closes
                }
            }
            hits.values.toList()
        } finally {
            runCatching { socket.close() }
            runCatching { if (lock?.isHeld == true) lock.release() }
        }
    }

    private companion object {
        const val SEARCH_MS = 4_000L
    }
}
