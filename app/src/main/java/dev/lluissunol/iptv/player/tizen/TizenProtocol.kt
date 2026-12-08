package dev.lluissunol.iptv.player.tizen

import dev.lluissunol.iptv.R
import dev.lluissunol.iptv.i18n.UiText
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.security.SecureRandom

/**
 * Wire format of the Open IPTV TV app (Samsung/Tizen) receiver:
 * follows the receiver contract (payload v1, `cast.*` events over the
 * Multiscreen channel); the channel route was verified on a real Samsung TV on 2026-12-08.
 */
internal object TizenProtocol {
    const val APP_ID = "IptvTyzen0.IptvTyzen"
    const val CHANNEL = "dev.lluissunol.openiptv.cast"

    /** base64("Open IPTV"): the client name the TV shows; a constant so no Android Base64 is needed. */
    const val CLIENT_NAME_B64 = "T3BlbiBJUFRW"

    const val MAX_PAYLOAD_BYTES = 8192
    const val MAX_URL_CHARS = 4096
    const val MAX_TITLE_CHARS = 200

    private val random = SecureRandom()

    fun appUrl(ip: String) = "http://$ip:8001/api/v2/applications/$APP_ID"

    fun channelUrl(ip: String, secure: Boolean): String {
        val path = "/api/v2/channels/$CHANNEL?name=$CLIENT_NAME_B64"
        return if (secure) "wss://$ip:8002$path" else "ws://$ip:8001$path"
    }

    /** 8–16 random hex characters; one per send. */
    fun newId(): String = ByteArray(6).also(random::nextBytes).joinToString("") { "%02x".format(it) }

    /**
     * The v1 payload as compact JSON, or null when the URL cannot be used
     * (not http(s), whitespace, too long) so nothing is sent.
     */
    fun payload(id: String, url: String, title: String, type: TizenType, logo: String?): String? {
        if (!isHttpUrl(url) || url.length > MAX_URL_CHARS) return null
        fun build(withLogo: Boolean) = buildJsonObject {
            put("v", 1)
            put("id", id)
            put("url", url)
            put("title", title.take(MAX_TITLE_CHARS))
            put("type", type.wire)
            if (withLogo && logo != null) put("logo", logo)
        }.toString()
        val usableLogo = logo != null && isHttpUrl(logo) && logo.length <= MAX_URL_CHARS
        val full = build(usableLogo)
        if (full.toByteArray().size <= MAX_PAYLOAD_BYTES) return full
        val bare = build(false)
        return bare.takeIf { it.toByteArray().size <= MAX_PAYLOAD_BYTES }
    }

    private fun isHttpUrl(s: String): Boolean =
        (s.startsWith("http://", true) || s.startsWith("https://", true)) && s.none { it.isWhitespace() }

    /** `{"method":"ms.channel.emit", ...}` with [data] already serialised as JSON text. */
    fun emit(event: String, data: String): String = buildJsonObject {
        put("method", "ms.channel.emit")
        put("params", buildJsonObject {
            put("event", event)
            put("data", data)
            put("to", "broadcast")
        })
    }.toString()

    fun hello() = emit("cast.hello", "{}")
    fun play(payload: String) = emit("cast.play", payload)

    fun parseEvent(text: String): TizenEvent {
        val root = try {
            Json.parseToJsonElement(text).jsonObject
        } catch (_: Exception) {
            return TizenEvent.Other
        }
        val data = dataOf(root["data"])
        return when (root["event"]?.stringOrNull()) {
            "ms.channel.connect" -> TizenEvent.Connect(
                hostPresent = (data?.get("clients") as? JsonArray)?.any { c ->
                    (c as? JsonObject)?.get("isHost")?.let { runCatching { it.jsonPrimitive.boolean }.getOrNull() } == true
                } == true
            )
            "ms.channel.unauthorized" -> TizenEvent.Unauthorized
            "cast.ready" -> TizenEvent.Ready
            "cast.ack" -> TizenEvent.Ack(
                id = data?.get("id")?.stringOrNull().orEmpty(),
                ok = data?.get("ok")?.let { runCatching { it.jsonPrimitive.boolean }.getOrNull() } ?: false,
                code = data?.get("code")?.stringOrNull()
            )
            "cast.status" -> TizenEvent.Status(
                id = data?.get("id")?.stringOrNull().orEmpty(),
                state = data?.get("state")?.stringOrNull().orEmpty(),
                code = data?.get("code")?.stringOrNull()
            )
            else -> TizenEvent.Other
        }
    }

    /** `data` may arrive as JSON text or already as an object. */
    private fun dataOf(e: JsonElement?): JsonObject? = when (e) {
        is JsonObject -> e
        is JsonPrimitive -> if (e.isString) {
            runCatching { Json.parseToJsonElement(e.content).jsonObject }.getOrNull()
        } else null
        else -> null
    }

    private fun JsonElement.stringOrNull(): String? = (this as? JsonPrimitive)?.contentOrNull

    /** `GET /applications/<id>`: 200 = installed; `running`/`visible` as reported. */
    fun parseAppInfo(body: String): TizenAppInfo {
        val o = runCatching { Json.parseToJsonElement(body).jsonObject }.getOrNull()
        fun flag(k: String) = o?.get(k)?.let { runCatching { it.jsonPrimitive.boolean }.getOrNull() } ?: false
        return TizenAppInfo(running = flag("running"), visible = flag("visible"))
    }

    /** A code from the TV is untrusted: 32 chars of `[A-Za-z0-9_]`, or `UNKNOWN`. */
    fun safeCode(code: String?): String =
        (code ?: "").take(32).filter { (it in 'A'..'Z') || (it in 'a'..'z') || (it in '0'..'9') || it == '_' }
            .ifEmpty { "UNKNOWN" }

    /** Readable message for a rejection / playback code of the contract (§4). */
    fun message(code: String?): UiText {
        val c = safeCode(code)
        return when (c) {
            "BAD_URL" -> UiText.of(R.string.tizen_error_bad_url, c)
            "BAD_FORMAT", "BAD_VERSION", "NO_URL", "BAD_TYPE", "TOO_LARGE" -> UiText.of(R.string.tizen_error_bad_request, c)
            "OPEN_FAILED", "PREPARE_FAILED" -> UiText.of(R.string.tizen_error_open, c)
            "PREPARE_TIMEOUT" -> UiText.of(R.string.tizen_error_timeout, c)
            "PLAYBACK_ERROR" -> UiText.of(R.string.tizen_error_playback, c)
            "NETWORK" -> UiText.of(R.string.tizen_error_network, c)
            else -> UiText.of(R.string.tizen_error_generic, c)
        }
    }
}

internal enum class TizenType(val wire: String) { LIVE("live"), MOVIE("movie"), EPISODE("episode") }

internal data class TizenAppInfo(val running: Boolean, val visible: Boolean)

internal sealed interface TizenEvent {
    /** [hostPresent]: `clients[]` lists the TV app (`isHost:true`). */
    data class Connect(val hostPresent: Boolean = false) : TizenEvent
    data object Unauthorized : TizenEvent
    data object Ready : TizenEvent
    data class Ack(val id: String, val ok: Boolean, val code: String?) : TizenEvent
    data class Status(val id: String, val state: String, val code: String?) : TizenEvent
    data object Other : TizenEvent
    /** Not from the wire: the socket closed. */
    data object Closed : TizenEvent
}
