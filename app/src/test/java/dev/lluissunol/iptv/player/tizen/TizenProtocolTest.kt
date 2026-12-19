package dev.lluissunol.iptv.player.tizen

import dev.lluissunol.iptv.R
import dev.lluissunol.iptv.i18n.UiText
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TizenProtocolTest {
    private val url = "http://provider.invalid/live/u/p/1.m3u8"

    @Test fun clientNameConstantIsBase64OfOpenIptv() {
        assertEquals(
            java.util.Base64.getEncoder().encodeToString("Open IPTV".toByteArray()),
            TizenProtocol.CLIENT_NAME_B64
        )
    }

    @Test fun urlsFollowTheContract() {
        assertEquals(
            "ws://192.168.7.20:8001/api/v2/channels/dev.lluissunol.openiptv.cast?name=T3BlbiBJUFRW",
            TizenProtocol.channelUrl("192.168.7.20", secure = false)
        )
        assertEquals(
            "wss://192.168.7.20:8002/api/v2/channels/dev.lluissunol.openiptv.cast?name=T3BlbiBJUFRW",
            TizenProtocol.channelUrl("192.168.7.20", secure = true)
        )
        assertEquals(
            "http://192.168.7.20:8001/api/v2/applications/IptvTyzen0.IptvTyzen",
            TizenProtocol.appUrl("192.168.7.20")
        )
    }

    @Test fun idIsHexAndRandom() {
        val a = TizenProtocol.newId()
        assertTrue(Regex("[0-9a-f]{8,16}").matches(a))
        assertTrue(a != TizenProtocol.newId())
    }

    @Test fun payloadHasV1FieldsAndOptionalLogo() {
        val o = Json.parseToJsonElement(TizenProtocol.payload("ab12cd34", url, "La 1", TizenType.EPISODE, "https://x.invalid/l.png")!!).jsonObject
        assertEquals("1", o["v"]!!.jsonPrimitive.content)
        assertEquals("episode", o["type"]!!.jsonPrimitive.content)
        assertEquals("https://x.invalid/l.png", o["logo"]!!.jsonPrimitive.content)
        val bare = Json.parseToJsonElement(TizenProtocol.payload("ab12cd34", url, "La 1", TizenType.LIVE, null)!!).jsonObject
        assertNull(bare["logo"])
    }

    @Test fun payloadRejectsBadUrlsAndClipsTitle() {
        assertNull(TizenProtocol.payload("i", "rtsp://x/y", "t", TizenType.LIVE, null))
        assertNull(TizenProtocol.payload("i", "http://x/a b", "t", TizenType.LIVE, null))
        assertNull(TizenProtocol.payload("i", "http://x/" + "a".repeat(5000), "t", TizenType.LIVE, null))
        val long = Json.parseToJsonElement(TizenProtocol.payload("i", url, "t".repeat(500), TizenType.LIVE, null)!!).jsonObject
        assertEquals(200, long["title"]!!.jsonPrimitive.content.length)
    }

    @Test fun emitWrapsDataAsJsonText() {
        val o = Json.parseToJsonElement(TizenProtocol.hello()).jsonObject
        assertEquals("ms.channel.emit", o["method"]!!.jsonPrimitive.content)
        val p = o["params"]!!.jsonObject
        assertEquals("cast.hello", p["event"]!!.jsonPrimitive.content)
        assertEquals("{}", p["data"]!!.jsonPrimitive.content)
        assertEquals("broadcast", p["to"]!!.jsonPrimitive.content)
    }

    @Test fun parsesEventsWithDataAsTextOrObject() {
        assertEquals(
            TizenEvent.Ack("x1", true, null),
            TizenProtocol.parseEvent("""{"event":"cast.ack","data":"{\"id\":\"x1\",\"ok\":true}"}""")
        )
        assertEquals(
            TizenEvent.Ack("", false, "BAD_URL"),
            TizenProtocol.parseEvent("""{"event":"cast.ack","data":{"id":"","ok":false,"code":"BAD_URL"}}""")
        )
        assertEquals(
            TizenEvent.Status("x1", "error", "NETWORK"),
            TizenProtocol.parseEvent("""{"event":"cast.status","data":{"id":"x1","state":"error","code":"NETWORK"}}""")
        )
        assertEquals(TizenEvent.Ready(), TizenProtocol.parseEvent("""{"event":"cast.ready","data":"{\"v\":1}"}"""))
        assertEquals(TizenEvent.Connect(false), TizenProtocol.parseEvent("""{"event":"ms.channel.connect","data":{}}"""))
        assertEquals(
            TizenEvent.Connect(true),
            TizenProtocol.parseEvent("""{"event":"ms.channel.connect","data":{"id":"c","clients":[{"id":"a","isHost":false},{"id":"b","isHost":true}]}}""")
        )
        assertEquals(
            TizenEvent.Connect(false),
            TizenProtocol.parseEvent("""{"event":"ms.channel.connect","data":"{\"clients\":[{\"isHost\":false}]}"}""")
        )
        assertEquals(TizenEvent.Unauthorized, TizenProtocol.parseEvent("""{"event":"ms.channel.unauthorized"}"""))
        assertEquals(TizenEvent.Other, TizenProtocol.parseEvent("not json"))
    }

    @Test fun appInfoReadsRunningAndVisible() {
        assertEquals(TizenAppInfo(true, false), TizenProtocol.parseAppInfo("""{"running":true,"visible":false}"""))
        assertEquals(TizenAppInfo(false, false), TizenProtocol.parseAppInfo("garbage"))
    }

    @Test fun everyContractCodeHasAReadableMessage() {
        assertEquals(UiText.of(R.string.tizen_error_bad_url, "BAD_URL"), TizenProtocol.message("BAD_URL"))
        for (c in listOf("BAD_FORMAT", "BAD_VERSION", "NO_URL", "BAD_TYPE", "TOO_LARGE")) {
            assertEquals(UiText.of(R.string.tizen_error_bad_request, c), TizenProtocol.message(c))
        }
        assertEquals(UiText.of(R.string.tizen_error_open, "OPEN_FAILED"), TizenProtocol.message("OPEN_FAILED"))
        assertEquals(UiText.of(R.string.tizen_error_open, "PREPARE_FAILED"), TizenProtocol.message("PREPARE_FAILED"))
        assertEquals(UiText.of(R.string.tizen_error_timeout, "PREPARE_TIMEOUT"), TizenProtocol.message("PREPARE_TIMEOUT"))
        assertEquals(UiText.of(R.string.tizen_error_playback, "PLAYBACK_ERROR"), TizenProtocol.message("PLAYBACK_ERROR"))
        assertEquals(UiText.of(R.string.tizen_error_network, "NETWORK"), TizenProtocol.message("NETWORK"))
        assertEquals(UiText.of(R.string.tizen_error_generic, "UNKNOWN"), TizenProtocol.message(null))
        assertNotNull(TizenProtocol.message("http://leak/x y"))
    }
}
