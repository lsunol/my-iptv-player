package dev.lluissunol.iptv.player.tizen

import dev.lluissunol.iptv.R
import dev.lluissunol.iptv.i18n.UiText
import dev.lluissunol.iptv.player.dlna.DlnaRenderer
import dev.lluissunol.iptv.player.dlna.HttpReply
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

// Synthetic addresses only (private ranges / documentation values); no real TV or provider.
private const val TV_IP = "192.168.7.20"
private const val SECRET_URL = "http://provider.invalid:8080/live/user/secret/1234.ts"
private val FAST = TizenTiming(connectMs = 40, readyMs = 60, ackMs = 120, launchMs = 600, pollMs = 5, pollTries = 3)

private fun evt(event: String, data: String = "{}") = buildJsonObject {
    put("event", event)
    put("data", data)
    put("from", "tv")
}.toString()

// The real TV lists its app as `isHost:true`; a bare connect means nobody is on the channel yet.
private val CONNECT = evt("ms.channel.connect", """{"id":"c","clients":[{"id":"x","isHost":true}]}""")
private val CONNECT_NOHOST = evt("ms.channel.connect", """{"id":"c","clients":[{"id":"x","isHost":false}]}""")
private val READY = evt("cast.ready", """{"v":1}""")
private fun ack(id: String, ok: Boolean = true, code: String? = null) =
    evt("cast.ack", """{"id":"$id","ok":$ok,"via":"channel"${if (code != null) ""","code":"$code"""" else ""}}""")
private fun status(id: String, state: String, code: String? = null) =
    evt("cast.status", """{"id":"$id","state":"$state"${if (code != null) ""","code":"$code"""" else ""}}""")

private class FakeChannel(val onSend: (FakeChannel, String) -> Unit = { _, _ -> }) : TizenChannel {
    val queue = Channel<String>(Channel.UNLIMITED)
    val sent = ArrayList<String>()
    var closed = false
    override val incoming: ReceiveChannel<String> get() = queue
    override fun send(text: String): Boolean {
        sent += text
        onSend(this, text)
        return true
    }

    override fun close() {
        closed = true
        queue.close()
    }

    fun push(text: String) { queue.trySend(text) }

    /** The decoded `cast.play` payloads sent so far. */
    fun plays(): List<kotlinx.serialization.json.JsonObject> = sent.mapNotNull {
        val params = Json.parseToJsonElement(it).jsonObject["params"]!!.jsonObject
        if (params["event"]!!.jsonPrimitive.content == "cast.play") {
            Json.parseToJsonElement(params["data"]!!.jsonPrimitive.content).jsonObject
        } else null
    }
}

private class FakeConnector(val factory: (String, Boolean) -> FakeChannel?) : TizenConnector {
    val opened = ArrayList<Boolean>()
    override suspend fun open(ip: String, secure: Boolean): TizenChannel? {
        opened += secure
        return factory(ip, secure)
    }
}

private class FakeHttp(
    var info: () -> HttpReply = { HttpReply(200, """{"name":"Open IPTV","running":false,"visible":false}""") },
    var post: suspend (String) -> HttpReply = { HttpReply(200, "") }
) : TizenHttp {
    val gets = ArrayList<String>()
    val posts = ArrayList<String>()
    override suspend fun get(url: String): HttpReply {
        gets += url
        return info()
    }

    override suspend fun post(url: String, json: String): HttpReply {
        posts += json
        return post(json)
    }
}

private fun app(running: Boolean, visible: Boolean) =
    HttpReply(200, """{"name":"Open IPTV","running":$running,"visible":$visible}""")

private val TARGET = TizenTarget(TV_IP, "Living Room")
private val REQUEST = TizenRequest(SECRET_URL, "Channel One", TizenType.LIVE, "http://logo.invalid/l.png")

private fun session(http: TizenHttp, connector: TizenConnector, ids: List<String> = listOf("aaaa1111", "bbbb2222", "cccc3333")): TizenSession {
    val it = ids.iterator()
    return TizenSession(
        http, connector,
        CoroutineScope(SupervisorJob() + Dispatchers.Unconfined),
        FAST, newId = { it.next() }
    )
}

private fun renderer(host: String, manufacturer: String?) = DlnaRenderer(
    id = host, name = "TV $host", manufacturer = manufacturer, model = null, host = host, controlUrl = "http://$host/c"
)

class TizenSessionTest {
    // ---- detection -------------------------------------------------------

    @Test fun detectKeepsOnlySamsungOrUnknownLocalHostsThatAnswer200() = runBlocking {
        val http = FakeHttp(info = { HttpReply(200, "{}") })
        val s = session(http, FakeConnector { _, _ -> null })
        s.detectNow(
            listOf(
                renderer("192.168.7.20", "Samsung Electronics"),
                renderer("192.168.7.21", "LG Electronics"),
                renderer("192.168.7.22", null),
                renderer("8.8.8.8", "Samsung Electronics")
            )
        )
        assertEquals(listOf("192.168.7.20", "192.168.7.22"), s.targets.value.map { it.ip }.sorted())
        assertEquals(2, http.gets.size)
        assertTrue(http.gets.all { it.startsWith("http://192.168.7.2") && it.endsWith("/api/v2/applications/IptvTyzen0.IptvTyzen") })
    }

    @Test fun detect404OrErrorHidesTheTarget() = runBlocking {
        val notFound = session(FakeHttp(info = { HttpReply(404, "") }), FakeConnector { _, _ -> null })
        notFound.detectNow(listOf(renderer(TV_IP, "Samsung")))
        assertTrue(notFound.targets.value.isEmpty())
        val broken = session(FakeHttp(info = { throw IOException("timeout") }), FakeConnector { _, _ -> null })
        broken.detectNow(listOf(renderer(TV_IP, "Samsung")))
        assertTrue(broken.targets.value.isEmpty())
    }

    // ---- sending ---------------------------------------------------------

    @Test fun hostInClientsSendsCastPlayEvenWhenGetSaysNotRunning() = runBlocking {
        // Real TV: running:false although the app is open and connected.
        val http = FakeHttp(info = { app(running = false, visible = false) })
        val ch = FakeChannel { c, text ->
            if ("cast.play" in text) c.push(ack("aaaa1111"))
        }.also { it.push(CONNECT) }
        val s = session(http, FakeConnector { _, _ -> ch })
        s.sendNow(TARGET, REQUEST)
        assertEquals(TizenPlayback.Playing(TARGET), s.playback.value)
        assertTrue(http.posts.isEmpty())
        assertEquals(1, ch.sent.count { "cast.hello" in it })
        val play = ch.plays().single()
        assertEquals("1", play["v"]!!.jsonPrimitive.content)
        assertEquals("aaaa1111", play["id"]!!.jsonPrimitive.content)
        assertEquals("live", play["type"]!!.jsonPrimitive.content)
        assertEquals(SECRET_URL, play["url"]!!.jsonPrimitive.content)
        assertEquals("Channel One", play["title"]!!.jsonPrimitive.content)
    }

    @Test fun helloAnsweredWithReadyPlaysDirectlyWithoutPost() = runBlocking {
        val http = FakeHttp()
        val ch = FakeChannel { c, text ->
            if ("cast.hello" in text) c.push(READY)
            if ("cast.play" in text) c.push(status("aaaa1111", "playing"))
        }.also { it.push(CONNECT_NOHOST) }
        val s = session(http, FakeConnector { _, _ -> ch })
        s.sendNow(TARGET, REQUEST)
        assertEquals(TizenPlayback.Playing(TARGET), s.playback.value)
        assertTrue(http.posts.isEmpty())
        assertEquals(1, ch.plays().size)
    }

    @Test fun noHostLaunchesWithASlowPostThenPlaysWhenReadyWithTheSameId() = runBlocking {
        val http = FakeHttp()
        val ch = FakeChannel { c, text ->
            if ("cast.play" in text) c.push(ack("aaaa1111"))
        }.also { it.push(CONNECT_NOHOST) }
        var postDone = false
        http.post = { ch.push(READY); delay(100); postDone = true; HttpReply(200, "true") }
        val s = session(http, FakeConnector { _, _ -> ch })
        s.sendNow(TARGET, REQUEST)
        assertEquals(TizenPlayback.Playing(TARGET), s.playback.value)
        assertEquals(1, http.posts.size)
        assertEquals("aaaa1111", Json.parseToJsonElement(http.posts[0]).jsonObject["id"]!!.jsonPrimitive.content)
        assertEquals("aaaa1111", ch.plays().single()["id"]!!.jsonPrimitive.content)
        assertFalse("the channel did not wait for the POST", postDone)
    }

    @Test fun launchPostThatAlreadyDeliveredThePayloadAcksByItself() = runBlocking {
        val http = FakeHttp()
        val ch = FakeChannel().also { it.push(CONNECT_NOHOST) }
        http.post = { ch.push(ack("aaaa1111")); HttpReply(200, "true") }
        val s = session(http, FakeConnector { _, _ -> ch })
        s.sendNow(TARGET, REQUEST)
        assertEquals(TizenPlayback.Playing(TARGET), s.playback.value)
        assertTrue("no cast.play when the launch ack arrived", ch.plays().isEmpty())
    }

    @Test fun launchPostRejectedGivesTheActionableMessage() = runBlocking {
        val http = FakeHttp()
        val ch = FakeChannel().also { it.push(CONNECT_NOHOST) }
        http.post = { HttpReply(500, "") }
        val s = session(http, FakeConnector { _, _ -> ch })
        s.sendNow(TARGET, REQUEST)
        assertEquals(UiText.of(R.string.tizen_error_no_ack), (s.playback.value as TizenPlayback.Failed).message)
        assertTrue(ch.closed)
        assertTrue(ch.plays().isEmpty())
    }

    @Test fun noHostAndNeverReadyFailsWithNoAck() = runBlocking {
        val http = FakeHttp()
        val ch = FakeChannel().also { it.push(CONNECT_NOHOST) }
        val s = session(http, FakeConnector { _, _ -> ch })
        s.sendNow(TARGET, REQUEST)
        assertEquals(UiText.of(R.string.tizen_error_no_ack), (s.playback.value as TizenPlayback.Failed).message)
        assertEquals(1, http.posts.size)
        assertTrue(ch.closed)
    }

    @Test fun hostPlayWithoutAckGivesTheActionableMessage() = runBlocking {
        val ch = FakeChannel().also { it.push(CONNECT) }
        val s = session(FakeHttp(), FakeConnector { _, _ -> ch })
        s.sendNow(TARGET, REQUEST)
        assertEquals(UiText.of(R.string.tizen_error_no_ack), (s.playback.value as TizenPlayback.Failed).message)
        assertEquals(1, ch.plays().size)
        assertTrue(ch.closed)
    }

    @Test fun noChannelFallsBackToPostAndRunningCheck() = runBlocking {
        var polls = 0
        val http = FakeHttp()
        http.info = { if (http.posts.isEmpty()) app(false, false) else { polls++; app(running = polls >= 2, visible = true) } }
        val connector = FakeConnector { _, _ -> null }
        val s = session(http, connector)
        s.sendNow(TARGET, REQUEST)
        assertEquals(TizenPlayback.Playing(TARGET), s.playback.value)
        assertEquals(1, http.posts.size)
        assertEquals(listOf(false, true), connector.opened)
    }

    @Test fun noChannelAndAppNeverRunningFails() = runBlocking {
        val http = FakeHttp(info = { app(false, false) })
        val s = session(http, FakeConnector { _, _ -> null })
        s.sendNow(TARGET, REQUEST)
        assertEquals(UiText.of(R.string.tizen_error_no_ack), (s.playback.value as TizenPlayback.Failed).message)
    }

    @Test fun unauthorizedOnWsRetriesOverWss() = runBlocking {
        val http = FakeHttp(info = { app(true, true) })
        val first = FakeChannel().also { it.push(evt("ms.channel.unauthorized")) }
        val second = FakeChannel { c, text -> if ("cast.play" in text) c.push(ack("aaaa1111")) }.also { it.push(CONNECT) }
        val connector = FakeConnector { _, secure -> if (secure) second else first }
        val s = session(http, connector)
        s.sendNow(TARGET, REQUEST)
        assertEquals(listOf(false, true), connector.opened)
        assertTrue(first.closed)
        assertEquals(TizenPlayback.Playing(TARGET), s.playback.value)
    }

    @Test fun ackRejectionShowsTheContractCode() = runBlocking {
        val http = FakeHttp(info = { app(true, true) })
        val ch = FakeChannel { c, text -> if ("cast.play" in text) c.push(ack("", ok = false, code = "BAD_URL")) }
            .also { it.push(CONNECT) }
        val s = session(http, FakeConnector { _, _ -> ch })
        s.sendNow(TARGET, REQUEST)
        assertEquals(
            TizenPlayback.Failed(TARGET, UiText.of(R.string.tizen_error_bad_url, "BAD_URL")),
            s.playback.value
        )
    }

    @Test fun laterPlaybackErrorReachesTheUi() = runBlocking {
        val http = FakeHttp(info = { app(true, true) })
        val ch = FakeChannel { c, text -> if ("cast.play" in text) c.push(ack("aaaa1111")) }.also { it.push(CONNECT) }
        val s = session(http, FakeConnector { _, _ -> ch })
        s.sendNow(TARGET, REQUEST)
        assertEquals(TizenPlayback.Playing(TARGET), s.playback.value)
        ch.push(status("aaaa1111", "error", "OPEN_FAILED"))
        // Unconfined scope: the monitor has already consumed the message.
        assertEquals(
            TizenPlayback.Failed(TARGET, UiText.of(R.string.tizen_error_open, "OPEN_FAILED")),
            s.playback.value
        )
    }

    @Test fun notInstalledOn404() = runBlocking {
        val s = session(FakeHttp(info = { HttpReply(404, "") }), FakeConnector { _, _ -> null })
        s.sendNow(TARGET, REQUEST)
        assertEquals(UiText.of(R.string.tizen_error_not_installed), (s.playback.value as TizenPlayback.Failed).message)
    }

    @Test fun unreachableTvGivesTheActionableMessage() = runBlocking {
        val s = session(FakeHttp(info = { throw IOException("connect timed out") }), FakeConnector { _, _ -> null })
        s.sendNow(TARGET, REQUEST)
        assertEquals(UiText.of(R.string.tizen_error_no_ack), (s.playback.value as TizenPlayback.Failed).message)
    }

    @Test fun badUrlIsRejectedLocallyAndNothingIsSent() = runBlocking {
        val http = FakeHttp()
        val s = session(http, FakeConnector { _, _ -> null })
        s.sendNow(TARGET, REQUEST.copy(url = "rtsp://x/y"))
        assertEquals(UiText.of(R.string.tizen_error_bad_url, "BAD_URL"), (s.playback.value as TizenPlayback.Failed).message)
        assertTrue(http.gets.isEmpty() && http.posts.isEmpty())
    }

    @Test fun channelChangeReusesTheConnectionWithANewId() = runBlocking {
        val http = FakeHttp(info = { app(true, true) })
        val ch = FakeChannel { c, text ->
            if ("cast.play" in text) {
                val id = Regex("""\\"id\\":\\"(\w+)\\"""").find(text)!!.groupValues[1]
                c.push(ack(id))
            }
        }.also { it.push(CONNECT) }
        val connector = FakeConnector { _, _ -> ch }
        val s = session(http, connector)
        s.sendNow(TARGET, REQUEST)
        s.sendNow(TARGET, REQUEST.copy(title = "Two", type = TizenType.MOVIE))
        assertEquals(1, connector.opened.size)
        assertEquals(1, http.gets.size)
        assertEquals(listOf("aaaa1111", "bbbb2222"), ch.plays().map { it["id"]!!.jsonPrimitive.content })
        assertEquals("movie", ch.plays()[1]["type"]!!.jsonPrimitive.content)
        assertEquals(TizenPlayback.Playing(TARGET), s.playback.value)
    }

    @Test fun cancelledWhileConnectingClosesTheSocket() = runBlocking {
        val http = FakeHttp(info = { app(true, true) })
        val ch = FakeChannel() // never answers: connect() waits
        val s = session(http, FakeConnector { _, _ -> ch })
        s.send(TARGET, REQUEST)
        assertFalse(ch.closed)
        s.stop()
        assertTrue(ch.closed)
        assertEquals(TizenPlayback.Idle, s.playback.value)
    }

    @Test fun codeFromTheTvIsSanitised() {
        assertEquals("UNKNOWN", TizenProtocol.safeCode("<>!"))
        assertEquals("OPEN_FAILED", TizenProtocol.safeCode("OPEN_FAILED"))
        assertEquals(32, TizenProtocol.safeCode("A".repeat(500)).length)
    }

    @Test fun stopClosesTheConnectionAndGoesIdle() = runBlocking {
        val http = FakeHttp(info = { app(true, true) })
        val ch = FakeChannel { c, text -> if ("cast.play" in text) c.push(ack("aaaa1111")) }.also { it.push(CONNECT) }
        val s = session(http, FakeConnector { _, _ -> ch })
        s.sendNow(TARGET, REQUEST)
        s.stop()
        assertTrue(ch.closed)
        assertEquals(TizenPlayback.Idle, s.playback.value)
        assertFalse(ch.sent.any { "stop" in it })
    }
}
