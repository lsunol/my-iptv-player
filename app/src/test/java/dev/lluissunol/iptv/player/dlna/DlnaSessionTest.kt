package dev.lluissunol.iptv.player.dlna

import dev.lluissunol.iptv.R
import dev.lluissunol.iptv.i18n.UiText
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

private const val OK_BODY = "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\"><s:Body/></s:Envelope>"

private class FakeTransport(
    val onPost: (action: String, body: String) -> HttpReply = { _, _ -> HttpReply(200, OK_BODY) },
    val description: String = fixture("description-nested.xml")
) : DlnaTransport {
    val actions = ArrayList<String>()
    val bodies = ArrayList<String>()
    override suspend fun fetch(url: String): String = description
    override suspend fun post(url: String, soapAction: String, body: String): HttpReply {
        val action = soapAction.substringAfter('#').trim('"')
        actions += action
        bodies += body
        return onPost(action, body)
    }
}

private class FakeDiscoverer(val hits: List<SsdpHit>) : DlnaDiscoverer {
    override suspend fun discover(): List<SsdpHit> = hits
}

private fun hit(ip: String, host: String = ip) =
    SsdpHit(ip, SsdpResponse("http://$host:9197/dmr", null, null))

private val TV = DlnaRenderer(
    id = "u", name = "Living Room TV", manufacturer = null, model = null,
    host = "192.168.1.50", controlUrl = "http://192.168.1.50:9197/upnp/control/avt"
)

private fun session(t: DlnaTransport, d: DlnaDiscoverer = FakeDiscoverer(emptyList()), now: () -> Long = { 0L }) =
    DlnaSession(t, d, CoroutineScope(SupervisorJob() + Dispatchers.Unconfined), pollMs = 3_600_000, playRetryMs = 0, now = now)

class DlnaSessionTest {
    @Test fun sendRunsStopSetUriPlayAndEndsPlaying() = runBlocking {
        val t = FakeTransport()
        val s = session(t)
        s.sendNow(TV, "http://h/live/u/p/1.m3u8", "Chan")
        assertEquals(listOf("Stop", "SetAVTransportURI", "Play"), t.actions)
        assertEquals(DlnaPlayback.Playing(TV), s.playback.value)
        assertEquals(TV, s.current)
        s.stopNow()
        assertEquals(DlnaPlayback.Idle, s.playback.value)
        assertEquals("Stop", t.actions.last())
    }

    @Test fun mime714TriesTheNextCandidate() = runBlocking {
        var sets = 0
        val t = FakeTransport(onPost = { a, _ ->
            if (a == "SetAVTransportURI" && sets++ == 0) HttpReply(500, fixture("fault-714.xml")) else HttpReply(200, OK_BODY)
        })
        val s = session(t)
        s.sendNow(TV, "http://h/1.m3u8", "Chan")
        assertEquals(2, t.actions.count { it == "SetAVTransportURI" })
        assertTrue(t.bodies[2].contains("application/x-mpegURL"))
        assertEquals(DlnaPlayback.Playing(TV), s.playback.value)
        s.stopNow()
    }

    @Test fun allMimesRejectedGivesFormatError() = runBlocking {
        val t = FakeTransport(onPost = { a, _ ->
            if (a == "SetAVTransportURI") HttpReply(500, fixture("fault-714.xml")) else HttpReply(200, OK_BODY)
        })
        val s = session(t)
        s.sendNow(TV, "http://h/1.ts", "Chan")
        val failed = s.playback.value as DlnaPlayback.Failed
        assertEquals(UiText.of(R.string.cast_playback_format), failed.message)
        assertEquals(2, t.actions.count { it == "SetAVTransportURI" })
    }

    @Test fun playRetriesOnceOn701() = runBlocking {
        var plays = 0
        val body701 = fixture("fault-714.xml").replace("714", "701")
        val t = FakeTransport(onPost = { a, _ ->
            if (a == "Play" && plays++ == 0) HttpReply(500, body701) else HttpReply(200, OK_BODY)
        })
        val s = session(t)
        s.sendNow(TV, "http://h/1.mp4", "Chan")
        assertEquals(2, t.actions.count { it == "Play" })
        assertEquals(DlnaPlayback.Playing(TV), s.playback.value)
        s.stopNow()
    }

    @Test fun http403MeansTheTvRejectedThePhone() = runBlocking {
        val t = FakeTransport(onPost = { a, _ -> if (a == "Stop") HttpReply(200, OK_BODY) else HttpReply(403, "") })
        val s = session(t)
        s.sendNow(TV, "http://h/1.m3u8", "Chan")
        assertEquals(UiText.of(R.string.dlna_error_rejected), (s.playback.value as DlnaPlayback.Failed).message)
    }

    @Test fun unknownExtensionIsNeverSent() = runBlocking {
        val t = FakeTransport()
        val s = session(t)
        s.sendNow(TV, "http://h/live/u/p/1", "Chan")
        assertTrue(s.playback.value is DlnaPlayback.Failed)
        assertTrue(t.actions.isEmpty())
    }

    @Test fun ioErrorMapsToUnreachable() = runBlocking {
        val t = FakeTransport(onPost = { _, _ -> throw IOException("down") })
        val s = session(t)
        s.sendNow(TV, "http://h/1.m3u8", "Chan")
        assertEquals(UiText.of(R.string.dlna_error_unreachable), (s.playback.value as DlnaPlayback.Failed).message)
    }

    @Test fun urlWithAmpersandIsEscapedInUriAndDoubleEscapedInMetadata() = runBlocking {
        val t = FakeTransport()
        val s = session(t)
        s.sendNow(TV, "http://h/a.m3u8?x=1&y=2", "Chan")
        val set = t.bodies[t.actions.indexOf("SetAVTransportURI")]
        assertTrue(set.contains("<CurrentURI>http://h/a.m3u8?x=1&amp;y=2</CurrentURI>"))
        assertTrue(set.contains("x=1&amp;amp;y=2"))
        s.stopNow()
    }

    @Test fun stoppedTwiceRightAfterPlayIsALoadFailure() = runBlocking {
        var clock = 0L
        val stopped = fixture("transport-info-stopped.xml")
        val t = FakeTransport(onPost = { a, _ -> if (a == "GetTransportInfo") HttpReply(200, stopped) else HttpReply(200, OK_BODY) })
        val s = session(t, now = { clock })
        s.sendNow(TV, "http://h/1.m3u8", "Chan")
        clock = 3_000
        assertTrue(s.pollOnce(TV))
        assertEquals(DlnaPlayback.Playing(TV), s.playback.value)
        assertEquals(false, s.pollOnce(TV))
        assertEquals(UiText.of(R.string.cast_playback_load), (s.playback.value as DlnaPlayback.Failed).message)
    }

    @Test fun stoppedLongAfterPlayMeansTheTvStopped() = runBlocking {
        var clock = 0L
        val stopped = fixture("transport-info-stopped.xml")
        val t = FakeTransport(onPost = { a, _ -> if (a == "GetTransportInfo") HttpReply(200, stopped) else HttpReply(200, OK_BODY) })
        val s = session(t, now = { clock })
        s.sendNow(TV, "http://h/1.m3u8", "Chan")
        clock = 60_000
        s.pollOnce(TV); s.pollOnce(TV)
        assertEquals(UiText.of(R.string.dlna_error_stopped), (s.playback.value as DlnaPlayback.Failed).message)
    }

    // ---- discovery rules ----
    @Test fun searchKeepsOnlyLocalSameHostRenderersWithSink() = runBlocking {
        val t = FakeTransport(onPost = { _, _ -> HttpReply(200, fixture("protocolinfo-sink.xml")) })
        val discoverer = FakeDiscoverer(listOf(
            hit("192.168.1.50"),
            hit("192.168.1.60", host = "192.168.1.61"), // answered from another IP than LOCATION
            hit("8.8.8.8")                              // not a LAN address
        ))
        val s = session(t, discoverer)
        s.searchNow()
        val done = s.search.value as DlnaSearchState.Done
        assertEquals(1, done.devices.size)
        val d = done.devices.single()
        assertEquals("Living Room TV", d.name)
        assertTrue("video/mp4" in d.sinkMimes)
    }

    @Test fun searchWithoutWifiReportsIt() = runBlocking {
        val noWifi = object : DlnaDiscoverer {
            override suspend fun discover(): List<SsdpHit> = throw DlnaException(UiText.of(R.string.dlna_error_no_wifi))
        }
        val s = session(FakeTransport(), noWifi)
        s.searchNow()
        val done = s.search.value as DlnaSearchState.Done
        assertTrue(done.devices.isEmpty())
        assertEquals(UiText.of(R.string.dlna_error_no_wifi), done.error)
    }
}

class LocalNetworkAndProbeTest {
    @Test fun permissionIsRequestedOnApi37OrWhenKnown() {
        assertTrue(LocalNetworkPermission.needsRequest(37, permissionKnown = false, granted = false))
        assertTrue(LocalNetworkPermission.needsRequest(36, permissionKnown = true, granted = false))
        assertEquals(false, LocalNetworkPermission.needsRequest(36, permissionKnown = false, granted = false))
        assertEquals(false, LocalNetworkPermission.needsRequest(24, permissionKnown = false, granted = false))
        assertEquals(false, LocalNetworkPermission.needsRequest(37, permissionKnown = true, granted = true))
    }

    @Test fun epermAndSecurityExceptionAreMissingPermission() {
        assertTrue(LocalNetworkPermission.isPermissionFailure(java.net.SocketException("sendto failed: EPERM (Operation not permitted)")))
        assertTrue(LocalNetworkPermission.isPermissionFailure(SecurityException("x")))
        assertTrue(LocalNetworkPermission.isPermissionFailure(RuntimeException("wrap", SecurityException("x"))))
        assertEquals(false, LocalNetworkPermission.isPermissionFailure(java.net.SocketTimeoutException("timeout")))
    }

    @Test fun discoveryEpermShowsPermissionMessage() = runBlocking {
        val d = object : DlnaDiscoverer {
            override suspend fun discover(): List<SsdpHit> = throw java.net.SocketException("sendto failed: EPERM (Operation not permitted)")
        }
        val s = session(FakeTransport(), d)
        s.searchNow()
        val done = s.search.value as DlnaSearchState.Done
        assertTrue(done.permissionDenied)
        assertEquals(UiText.of(R.string.dlna_error_permission), done.error)
    }

    private fun probed(plain: Int?, identified: Int?, t: FakeTransport) = DlnaSession(
        t, FakeDiscoverer(emptyList()), CoroutineScope(SupervisorJob() + Dispatchers.Unconfined),
        pollMs = 3_600_000, playRetryMs = 0, probe = StreamProbe { _, id -> if (id) identified else plain }
    )

    @Test fun probe403OnlyWithoutUserAgentBlocksTheSend() = runBlocking {
        val t = FakeTransport()
        val s = probed(403, 200, t)
        s.sendNow(TV, "http://h/live/u/p/1.m3u8", "Chan")
        assertTrue(t.actions.isEmpty())
        assertEquals(DlnaPlayback.Failed(TV, UiText.of(R.string.dlna_error_provider_blocked)), s.playback.value)
    }

    @Test fun probe403WithAndWithoutUserAgentStillSends() = runBlocking {
        for (identified in listOf(403, null, 401, 500)) {
            val t = FakeTransport()
            val s = probed(403, identified, t)
            s.sendNow(TV, "http://h/live/u/p/1.m3u8", "Chan")
            assertEquals("identified $identified", DlnaPlayback.Playing(TV), s.playback.value)
            s.stopNow()
        }
    }

    @Test fun otherProbeResultsStillSend() = runBlocking {
        for (status in listOf(null, 200, 404, 401, 500)) {
            val t = FakeTransport()
            val s = probed(status, 200, t)
            s.sendNow(TV, "http://h/live/u/p/1.m3u8", "Chan")
            assertEquals("status $status", DlnaPlayback.Playing(TV), s.playback.value)
            s.stopNow()
        }
    }

    @Test fun forgetThenStopStillSendsStopToTheTv() = runBlocking {
        val t = FakeTransport()
        val s = session(t)
        s.sendNow(TV, "http://h/live/u/p/1.m3u8", "Chan")
        val before = t.actions.count { it == "Stop" }
        s.forget()
        s.stop()
        assertEquals(before + 1, t.actions.count { it == "Stop" })
        assertEquals(DlnaPlayback.Idle, s.playback.value)
        assertEquals(null, s.current)
    }

    @Test fun sanitizerHidesHostsAndAddresses() {
        for (m in listOf(
            "Unable to resolve host \"provider.example\": No address",
            "Failed to connect to provider.example/203.0.113.5:8080",
            "failed to connect to /203.0.113.5:8080"
        )) {
            val out = DlnaLog.sanitize(m)
            assertFalse(out, out.contains("provider") || out.contains("203.0.113") || out.contains("8080"))
        }
    }
}
