package dev.lluissunol.iptv.player.tizen

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.flow.first
import org.junit.Assert.assertTrue
import org.junit.Assume
import org.junit.Test

/**
 * Live check of the real [TizenSession] against a Samsung TV that has the Open IPTV
 * app installed: `LIVE_TV_HOST=<ip> ./gradlew :app:testDebugUnitTest --tests "*LiveTizenProbeTest*" -i`.
 * Skipped without LIVE_TV_HOST. Plays a public test stream; prints states, never the URL.
 */
class LiveTizenProbeTest {
    @Test
    fun sessionReachesPlaying() = runBlocking {
        val host = System.getenv("LIVE_TV_HOST")
        Assume.assumeTrue(!host.isNullOrBlank())
        val clients = TizenClients(null)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        val session = TizenSession(TizenHttpClient(clients), TizenWsConnector(clients), scope)
        val target = TizenTarget(host!!, "live-tv")
        val request = TizenRequest("https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8", "Prova Open IPTV", TizenType.LIVE, null)
        val t0 = System.currentTimeMillis()
        session.send(target, request)
        val final = withTimeoutOrNull(45_000) {
            session.playback.first {
                println("TIZEN state after ${System.currentTimeMillis() - t0} ms: ${it::class.simpleName}")
                it is TizenPlayback.Playing || it is TizenPlayback.Failed
            }
        }
        println("TIZEN final: ${final?.let { it::class.simpleName }}")
        if (final is TizenPlayback.Failed) println("TIZEN failed message: ${final.message}")
        delay(3_000) // let a later cast.status error surface
        println("TIZEN after 3 s: ${session.playback.value::class.simpleName}")
        val ok = session.playback.value is TizenPlayback.Playing
        session.stop()
        scope.cancel()
        assertTrue("TizenSession did not reach Playing", ok)
    }
}
