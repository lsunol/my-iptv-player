package dev.lluissunol.iptv.player.tizen

import dev.lluissunol.iptv.R
import dev.lluissunol.iptv.data.model.PlaylistConfig
import dev.lluissunol.iptv.data.model.PlaylistKind
import dev.lluissunol.iptv.i18n.UiText
import dev.lluissunol.iptv.player.dlna.HttpReply
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// Synthetic addresses and credentials only; no real TV or provider.
private const val IP = "192.168.7.20"
private val FAST = TizenSourceTiming(connectMs = 40, readyMs = 60, launchMs = 400, ackMs = 80, confirmMs = 300)
private val XTREAM = PlaylistConfig(
    id = "l1", name = "My provider", kind = PlaylistKind.XTREAM,
    server = "provider.invalid:8080/", username = "user", password = "s3cret pass"
)
private val M3U = PlaylistConfig(id = "l2", name = "List", kind = PlaylistKind.URL, url = " http://provider.invalid/list.m3u?k=1 ")

private fun ev(event: String, data: String = "{}", from: String = "tvapp") = buildJsonObject {
    put("event", event)
    put("data", data)
    put("from", from)
}.toString()

private val CONNECT = ev("ms.channel.connect", """{"id":"me","clients":[]}""")
private val READY = ev("cast.ready", """{"v":1}""")
private fun ack(id: String, ok: Boolean = true, code: String? = null) =
    ev("cast.ack", """{"id":"$id","ok":$ok,"via":"channel"${if (code != null) ""","code":"$code"""" else ""}}""")
private fun status(id: String, state: String, code: String = "") =
    ev("cast.source.status", """{"id":"$id","state":"$state","code":"$code"}""")

private class Chan(val onSend: (Chan, JsonObject) -> Unit) : TizenChannel {
    val queue = Channel<String>(Channel.UNLIMITED)
    val sent = ArrayList<JsonObject>()
    var closed = false
    override val incoming: ReceiveChannel<String> get() = queue
    override fun send(text: String): Boolean {
        val params = Json.parseToJsonElement(text).jsonObject["params"]!!.jsonObject
        sent += params
        onSend(this, params)
        return true
    }
    override fun close() { closed = true; queue.close() }
    fun push(s: String) { queue.trySend(s) }
    fun events() = sent.map { it["event"]!!.jsonPrimitive.content }
}

private fun JsonObject.event() = this["event"]!!.jsonPrimitive.content
private fun JsonObject.to() = this["to"]!!.jsonPrimitive.content
private fun JsonObject.data() = Json.parseToJsonElement(this["data"]!!.jsonPrimitive.content).jsonObject

private class Conn(val make: () -> Chan?) : TizenConnector {
    var last: Chan? = null
    override suspend fun open(ip: String, secure: Boolean): TizenChannel? = make()?.also { last = it }
}

private class Http(val code: Int = 200) : TizenHttp {
    val posts = ArrayList<String>()
    override suspend fun get(url: String) = HttpReply(code, "{}")
    override suspend fun post(url: String, json: String): HttpReply { posts += json; return HttpReply(200, "") }
}

private fun sender(http: TizenHttp, conn: TizenConnector) = TizenSourceSender(http, conn, FAST, newId = { "id1" })
private val TV = TizenTarget(IP, "Living room")

class TizenSourceSenderTest {
    @Test fun appOpenAddressedToTheAppThenConfirmedOnTv() = runBlocking {
        val conn = Conn {
            Chan { c, p ->
                when (p.event()) {
                    "cast.hello" -> c.push(READY)
                    "cast.source" -> { c.push(ack("id1")); c.push(status("id1", "added")) }
                }
            }.also { it.push(CONNECT) }
        }
        val http = Http()
        val phases = ArrayList<SourceSendPhase>()
        val r = sender(http, conn).send(TV, XTREAM) { phases += it }
        assertEquals(SourceSendPhase.Done(updated = false), r)
        assertEquals(listOf(SourceSendPhase.Connecting, SourceSendPhase.ConfirmOnTv, r), phases)
        val ch = conn.last!!
        val src = ch.sent.single { it.event() == "cast.source" }
        assertEquals("tvapp", src.to())
        val d = src.data()
        assertEquals("xtream", d["type"]!!.jsonPrimitive.content)
        assertEquals("http://provider.invalid:8080", d["server"]!!.jsonPrimitive.content)
        assertEquals("user", d["username"]!!.jsonPrimitive.content)
        assertEquals("s3cret pass", d["password"]!!.jsonPrimitive.content)
        assertEquals("id1", d["id"]!!.jsonPrimitive.content)
        assertTrue(http.posts.isEmpty())
        assertTrue(ch.closed)
    }

    @Test fun appClosedLaunchesWithAnEmptyBodyNeverTheCredentials() = runBlocking {
        lateinit var chan: Chan
        val http = object : TizenHttp {
            val posts = ArrayList<String>()
            override suspend fun get(url: String) = HttpReply(200, "{}")
            override suspend fun post(url: String, json: String): HttpReply {
                posts += json
                chan.push(READY) // the app comes up and announces itself
                return HttpReply(200, "")
            }
        }
        val conn = Conn {
            Chan { c, p -> if (p.event() == "cast.source") { c.push(ack("id1")); c.push(status("id1", "updated")) } }
                .also { chan = it; it.push(CONNECT) }
        }
        val r = sender(http, conn).send(TV, M3U) {}
        assertEquals(SourceSendPhase.Done(updated = true), r)
        assertEquals(listOf("{}"), http.posts)
        val d = chan.sent.single { it.event() == "cast.source" }.data()
        assertEquals("m3u", d["type"]!!.jsonPrimitive.content)
        assertEquals("http://provider.invalid/list.m3u?k=1", d["url"]!!.jsonPrimitive.content)
    }

    @Test fun noAckToTheClientIdRetriesOnceAsBroadcast() = runBlocking {
        val conn = Conn {
            Chan { c, p ->
                when {
                    p.event() == "cast.hello" -> c.push(READY)
                    p.event() == "cast.source" && p.to() == "broadcast" -> { c.push(ack("id1")); c.push(status("id1", "declined")) }
                }
            }.also { it.push(CONNECT) }
        }
        val r = sender(Http(), conn).send(TV, XTREAM) {}
        assertEquals(SourceSendPhase.Declined, r)
        assertEquals(listOf("tvapp", "broadcast"), conn.last!!.sent.filter { it.event() == "cast.source" }.map { it.to() })
    }

    @Test fun olderTvAppThatIgnoresCastSourceAsksForAnUpdate() = runBlocking {
        val conn = Conn { Chan { c, p -> if (p.event() == "cast.hello") c.push(READY) }.also { it.push(CONNECT) } }
        val r = sender(Http(), conn).send(TV, XTREAM) {}
        assertEquals(SourceSendPhase.Failed(UiText.of(R.string.tizen_source_error_unsupported)), r)
    }

    @Test fun rejectionAndErrorStatusMapToReadableMessages() = runBlocking {
        val busy = Conn {
            Chan { c, p ->
                if (p.event() == "cast.hello") c.push(READY)
                if (p.event() == "cast.source") c.push(ack("id1", ok = false, code = "BUSY"))
            }.also { it.push(CONNECT) }
        }
        assertEquals(SourceSendPhase.Failed(UiText.of(R.string.tizen_source_error_busy)), sender(Http(), busy).send(TV, XTREAM) {})
        val auth = Conn {
            Chan { c, p ->
                if (p.event() == "cast.hello") c.push(READY)
                if (p.event() == "cast.source") { c.push(ack("id1")); c.push(status("id1", "error", "AUTH")) }
            }.also { it.push(CONNECT) }
        }
        assertEquals(SourceSendPhase.Failed(UiText.of(R.string.tizen_source_error_auth, "AUTH")), sender(Http(), auth).send(TV, XTREAM) {})
    }

    @Test fun nobodyAnswersOnTheTvTimesOut() = runBlocking {
        val conn = Conn {
            Chan { c, p ->
                if (p.event() == "cast.hello") c.push(READY)
                if (p.event() == "cast.source") c.push(ack("id1"))
            }.also { it.push(CONNECT) }
        }
        assertEquals(SourceSendPhase.Failed(UiText.of(R.string.tizen_source_error_no_answer)), sender(Http(), conn).send(TV, XTREAM) {})
    }

    @Test fun notInstalledIncompleteAndUnreachable() = runBlocking {
        val none = Conn { null }
        assertEquals(SourceSendPhase.Failed(UiText.of(R.string.tizen_error_not_installed)), sender(Http(404), none).send(TV, XTREAM) {})
        val incomplete = XTREAM.copy(password = "")
        assertEquals(SourceSendPhase.Failed(UiText.of(R.string.tizen_source_error_incomplete)), sender(Http(), none).send(TV, incomplete) {})
        assertEquals(SourceSendPhase.Failed(UiText.of(R.string.tizen_error_no_ack)), sender(Http(), none).send(TV, XTREAM) {})
    }

    @Test fun sourcePayloadRules() {
        assertNull(TizenProtocol.sourcePayload("x", M3U.copy(url = "ftp://h/l.m3u")))
        assertNull(TizenProtocol.sourcePayload("x", XTREAM.copy(username = " ")))
        assertNull(TizenProtocol.sourcePayload("x", XTREAM.copy(password = "p".repeat(600))))
        val d = Json.parseToJsonElement(TizenProtocol.sourcePayload("x", XTREAM)!!).jsonObject
        assertEquals(setOf("v", "id", "type", "name", "server", "username", "password"), d.keys)
        assertEquals(TizenEvent.Ready("abc"), TizenProtocol.parseEvent(ev("cast.ready", "{}", from = "abc")))
        assertEquals(TizenEvent.SourceStatus("i", "added", ""), TizenProtocol.parseEvent(status("i", "added")))
    }
}
