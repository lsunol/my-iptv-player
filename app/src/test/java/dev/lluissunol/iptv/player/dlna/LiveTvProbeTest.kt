package dev.lluissunol.iptv.player.dlna

import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assume
import org.junit.Test
import java.net.DatagramPacket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.MulticastSocket
import java.net.SocketTimeoutException

class LiveTvProbeTest {
    private class JvmDiscoverer : DlnaDiscoverer {
        override suspend fun discover(): List<SsdpHit> {
            val s = MulticastSocket(null); s.reuseAddress = true
            s.bind(InetSocketAddress(InetAddress.getByName(System.getenv("LIVE_TV_BIND")!!), 0)); s.soTimeout = 400
            val p = SsdpMessage.mSearch().toByteArray()
            val g = InetAddress.getByName(SsdpMessage.MULTICAST_HOST)
            repeat(2) { s.send(DatagramPacket(p, p.size, g, SsdpMessage.PORT)) }
            val hits = LinkedHashMap<String, SsdpHit>(); val buf = ByteArray(8192); val t = System.currentTimeMillis()
            while (System.currentTimeMillis() - t < 4000) try {
                val pk = DatagramPacket(buf, buf.size); s.receive(pk)
                val r = SsdpMessage.parseResponse(pk.data, pk.length) ?: continue
                println("SSDP from ${pk.address.hostAddress} loc=${r.location}")
                hits.putIfAbsent(r.location, SsdpHit(pk.address.hostAddress, r))
            } catch (_: SocketTimeoutException) {}
            s.close(); return hits.values.toList()
        }
    }

    @Test fun live() = runBlocking {
        Assume.assumeTrue(System.getenv("LIVE_TV") == "1")
        val host = System.getenv("LIVE_TV_HOST")
        Assume.assumeTrue("set LIVE_TV_BIND (local IP) and LIVE_TV_HOST (TV IP)",
            !host.isNullOrBlank() && !System.getenv("LIVE_TV_BIND").isNullOrBlank())
        val session = DlnaSession(DlnaClient(), JvmDiscoverer())
        session.searchNow()
        println("SEARCH: ${session.search.value}")
        val tv = (session.search.value as DlnaSearchState.Done).devices.first { it.controlUrl.contains(host!!) }
        session.sendNow(tv, "https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8", "Prova")
        println("SEND: ${session.playback.value}")
        repeat(3) { delay(2600); println("POLL: ${session.playback.value}") }
        session.stopNow()
    }
}
