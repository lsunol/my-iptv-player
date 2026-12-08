package dev.lluissunol.iptv.player.tizen

import dev.lluissunol.iptv.R
import dev.lluissunol.iptv.data.model.Channel
import dev.lluissunol.iptv.data.model.SourceType
import dev.lluissunol.iptv.i18n.UiText
import dev.lluissunol.iptv.player.dlna.DlnaException
import dev.lluissunol.iptv.player.dlna.DlnaLog
import dev.lluissunol.iptv.player.dlna.DlnaRenderer
import dev.lluissunol.iptv.player.dlna.HttpReply
import dev.lluissunol.iptv.player.dlna.LocalNetwork
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.io.IOException

/** HTTP towards the TV (REST API on :8001). Local IPv4 only, no redirects. */
internal interface TizenHttp {
    suspend fun get(url: String): HttpReply
    suspend fun post(url: String, json: String): HttpReply
}

/** One open Multiscreen channel connection. */
internal interface TizenChannel {
    val incoming: ReceiveChannel<String>
    fun send(text: String): Boolean
    fun close()
}

internal interface TizenConnector {
    /** Opens the channel; null when the socket could not be opened. */
    suspend fun open(ip: String, secure: Boolean): TizenChannel?
}

/** A TV that answered `GET /applications/<id>` with 200. */
internal data class TizenTarget(val ip: String, val name: String)

internal data class TizenRequest(val url: String, val title: String, val type: TizenType, val logo: String?) {
    companion object {
        fun of(channel: Channel) = TizenRequest(
            url = channel.url,
            title = channel.name,
            type = when (channel.sourceType) {
                SourceType.MOVIE -> TizenType.MOVIE
                SourceType.SERIES -> TizenType.EPISODE
                else -> TizenType.LIVE
            },
            logo = channel.logoUrl
        )
    }
}

internal sealed interface TizenPlayback {
    data object Idle : TizenPlayback
    data class Sending(val target: TizenTarget) : TizenPlayback
    data class Playing(val target: TizenTarget) : TizenPlayback
    data class Failed(val target: TizenTarget, val message: UiText) : TizenPlayback
}

internal data class TizenTiming(
    val connectMs: Long = 4_000,
    val ackMs: Long = 3_000,
    val launchMs: Long = 20_000,
    val pollMs: Long = 1_500,
    val pollTries: Int = 6
)

private class TizenFailure(val text: UiText) : Exception()

private sealed interface Outcome {
    data object Ok : Outcome
    data class Error(val code: String?) : Outcome
}

/**
 * Sends a channel to the Open IPTV app on a Samsung TV (contract section 5).
 * PROVISIONAL, not verified on a real TV. Never logs a stream URL.
 */
internal class TizenSession(
    private val http: TizenHttp,
    private val connector: TizenConnector,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    private val timing: TizenTiming = TizenTiming(),
    private val newId: () -> String = TizenProtocol::newId
) {
    private val _targets = MutableStateFlow<List<TizenTarget>>(emptyList())
    val targets: StateFlow<List<TizenTarget>> = _targets

    private val _playback = MutableStateFlow<TizenPlayback>(TizenPlayback.Idle)
    val playback: StateFlow<TizenPlayback> = _playback

    /** The TV in use; remembered so the next channel goes straight to it. */
    @Volatile
    var current: TizenTarget? = null
        private set

    private class Conn(val ip: String, val channel: TizenChannel)

    @Volatile
    private var conn: Conn? = null
    private var sendJob: Job? = null
    private var monitorJob: Job? = null
    private var detectJob: Job? = null

    // ---- detection -------------------------------------------------------

    /** Probes the renderers that may be a Samsung TV (manufacturer Samsung or unknown). */
    fun detect(renderers: List<DlnaRenderer>) {
        detectJob?.cancel()
        detectJob = scope.launch { detectNow(renderers) }
    }

    suspend fun detectNow(renderers: List<DlnaRenderer>) {
        val candidates = renderers
            .filter { r ->
                val m = r.manufacturer
                (m.isNullOrBlank() || m.contains("samsung", ignoreCase = true)) && LocalNetwork.isLocalIpv4(r.host)
            }
            .distinctBy { it.host }
        val found = coroutineScope {
            candidates.map { r ->
                async {
                    try {
                        val reply = http.get(TizenProtocol.appUrl(r.host))
                        if (reply.code == 200) TizenTarget(r.host, r.name) else null
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        null
                    }
                }
            }.awaitAll().filterNotNull()
        }
        DlnaLog.info("tizen detect: ${candidates.size} probed, ${found.size} with the app")
        _targets.value = found
    }

    // ---- sending ---------------------------------------------------------

    fun send(target: TizenTarget, request: TizenRequest) {
        val previous = sendJob
        sendJob = scope.launch {
            previous?.cancelAndJoin()
            sendNow(target, request)
        }
    }

    suspend fun sendNow(target: TizenTarget, request: TizenRequest) {
        monitorJob?.cancel()
        current = target
        _playback.value = TizenPlayback.Sending(target)
        val id = newId()
        try {
            val payload = TizenProtocol.payload(id, request.url, request.title, request.type, request.logo)
                ?: throw TizenFailure(TizenProtocol.message("BAD_URL"))
            val (channel, outcome) = deliver(target, id, payload)
            when (outcome) {
                Outcome.Ok -> {
                    DlnaLog.info("tizen send: ok (${request.type.wire})")
                    currentCoroutineContext().ensureActive() // stop() may have come in meanwhile
                    _playback.value = TizenPlayback.Playing(target)
                    if (channel != null) monitor(channel, id, target)
                }
                is Outcome.Error -> {
                    DlnaLog.info("tizen send: rejected (${TizenProtocol.safeCode(outcome.code)})")
                    _playback.value = TizenPlayback.Failed(target, TizenProtocol.message(outcome.code))
                }
            }
        } catch (e: TizenFailure) {
            _playback.value = TizenPlayback.Failed(target, e.text)
        } catch (e: DlnaException) {
            _playback.value = TizenPlayback.Failed(target, e.text)
        } catch (e: CancellationException) {
            // Cancelled mid-send (stop(), another send): never leave a half-open socket behind.
            closeConn()
            throw e
        } catch (e: Exception) {
            DlnaLog.warn("tizen send", e, target.ip)
            _playback.value = TizenPlayback.Failed(target, UiText.of(R.string.tizen_error_no_ack))
        }
    }

    private suspend fun deliver(target: TizenTarget, id: String, payload: String): Pair<TizenChannel?, Outcome> {
        // Channel change on an open connection: just a new cast.play.
        conn?.takeIf { it.ip == target.ip && !it.channel.incoming.isClosedForReceive }?.let { c ->
            if (c.channel.send(TizenProtocol.play(payload))) {
                awaitOutcome(c.channel, id, timing.ackMs)?.let { return c.channel to it }
            }
            closeConn()
        }

        val info = try {
            val reply = http.get(TizenProtocol.appUrl(target.ip))
            when (reply.code) {
                404 -> throw TizenFailure(UiText.of(R.string.tizen_error_not_installed))
                200 -> TizenProtocol.parseAppInfo(reply.body)
                else -> throw noAck()
            }
        } catch (e: IOException) {
            DlnaLog.warn("tizen detect", e, target.ip)
            throw noAck()
        }

        val (channel, readySeen) = connect(target.ip)
        channel?.send(TizenProtocol.hello()) // provokes a cast.ready from an app already connected
        if (channel != null && info.running && info.visible) {
            DlnaLog.info("tizen send: via channel (app in foreground)")
            channel.send(TizenProtocol.play(payload))
            val o = awaitOutcome(channel, id, timing.ackMs) ?: run { closeConn(); throw noAck() }
            return channel to o
        }

        // App not in the foreground: launch it with the payload as the body.
        DlnaLog.info("tizen send: launch POST (running=${info.running})")
        val reply = try {
            http.post(TizenProtocol.appUrl(target.ip), payload)
        } catch (e: IOException) {
            DlnaLog.warn("tizen launch", e, target.ip)
            closeConn()
            throw noAck()
        }
        if (reply.code !in 200..299) {
            DlnaLog.info("tizen launch: HTTP ${reply.code}")
            closeConn()
            throw noAck()
        }
        channel?.send(TizenProtocol.hello())
        if (channel == null) {
            // No acknowledgements without the channel: the app running is the only evidence.
            repeat(timing.pollTries) {
                delay(timing.pollMs)
                val running = try {
                    TizenProtocol.parseAppInfo(http.get(TizenProtocol.appUrl(target.ip)).body).running
                } catch (e: IOException) {
                    false
                }
                if (running) return null to Outcome.Ok
            }
            throw noAck()
        }
        var outcome = awaitLaunch(channel, id, readySeen)
        if (outcome == null) {
            DlnaLog.info("tizen send: no ack after launch, fallback cast.play")
            channel.send(TizenProtocol.play(payload)) // same id: the TV ignores a duplicate
            outcome = awaitOutcome(channel, id, timing.ackMs)
        }
        if (outcome == null) {
            closeConn()
            throw noAck()
        }
        return channel to outcome
    }

    private fun noAck() = TizenFailure(UiText.of(R.string.tizen_error_no_ack))

    /** Opens the channel (ws, then wss on failure or `unauthorized`). Second value: `cast.ready` was seen. */
    private suspend fun connect(ip: String): Pair<TizenChannel?, Boolean> {
        closeConn()
        for (secure in listOf(false, true)) {
            val ch = connector.open(ip, secure) ?: continue
            var ready = false
            var ok = true
            try {
                withTimeoutOrNull(timing.connectMs) {
                    while (true) {
                        when (next(ch)) {
                            TizenEvent.Connect -> return@withTimeoutOrNull
                            TizenEvent.Ready -> { ready = true; return@withTimeoutOrNull }
                            TizenEvent.Unauthorized, TizenEvent.Closed -> { ok = false; return@withTimeoutOrNull }
                            else -> Unit
                        }
                    }
                }
            } catch (t: Throwable) {
                ch.close() // cancelled while waiting: not yet in `conn`, nobody else would close it
                throw t
            }
            // A timeout is accepted: some TVs say nothing until the user allows the phone.
            if (!ok) {
                ch.close()
                continue
            }
            DlnaLog.info("tizen channel open (${if (secure) "wss" else "ws"})")
            conn = Conn(ip, ch)
            return ch to ready
        }
        return null to false
    }

    private suspend fun next(ch: TizenChannel): TizenEvent {
        val text = ch.incoming.receiveCatching().getOrNull() ?: return TizenEvent.Closed
        return TizenProtocol.parseEvent(text)
    }

    private fun outcomeOf(ev: TizenEvent, id: String): Outcome? = when {
        ev is TizenEvent.Ack && ev.ok && ev.id == id -> Outcome.Ok
        ev is TizenEvent.Ack && !ev.ok && (ev.id == id || ev.id.isEmpty()) -> Outcome.Error(ev.code)
        ev is TizenEvent.Status && ev.id == id && ev.state == "playing" -> Outcome.Ok
        ev is TizenEvent.Status && ev.id == id && ev.state == "error" -> Outcome.Error(ev.code)
        else -> null
    }

    /** Waits up to [ms] for an acknowledgement of [id]; null on timeout or a closed socket. */
    private suspend fun awaitOutcome(ch: TizenChannel, id: String, ms: Long): Outcome? =
        withTimeoutOrNull(ms) {
            var result: Outcome? = null
            while (result == null) {
                val ev = next(ch)
                if (ev == TizenEvent.Closed) break
                result = outcomeOf(ev, id)
            }
            result
        }

    /**
     * After the launch POST: the ack may come by itself; after `cast.ready` it gets
     * [TizenTiming.ackMs] more; the whole wait is capped at [TizenTiming.launchMs].
     */
    private suspend fun awaitLaunch(ch: TizenChannel, id: String, readyAlready: Boolean): Outcome? =
        withTimeoutOrNull(timing.launchMs) {
            var ready = readyAlready
            var result: Outcome? = null
            while (result == null) {
                val ev = if (ready) {
                    withTimeoutOrNull(timing.ackMs) { next(ch) } ?: break
                } else {
                    next(ch)
                }
                if (ev == TizenEvent.Closed) break
                result = outcomeOf(ev, id)
                if (ev == TizenEvent.Ready) ready = true
            }
            result
        }

    /** Keeps listening while playing: later errors reach the UI. */
    private fun monitor(ch: TizenChannel, id: String, target: TizenTarget) {
        monitorJob?.cancel()
        monitorJob = scope.launch {
            while (true) {
                val ev = next(ch)
                if (ev == TizenEvent.Closed) return@launch
                when (val o = outcomeOf(ev, id)) {
                    is Outcome.Error -> {
                        _playback.value = TizenPlayback.Failed(target, TizenProtocol.message(o.code))
                        return@launch
                    }
                    Outcome.Ok -> _playback.value = TizenPlayback.Playing(target)
                    null -> Unit
                }
            }
        }
    }

    private fun closeConn() {
        conn?.channel?.close()
        conn = null
    }

    // ---- leaving ---------------------------------------------------------

    /**
     * "Watch on phone": the contract has no stop event, so only the connection is
     * closed (the TV app keeps what it was playing until the remote's Back).
     */
    fun stop() {
        sendJob?.cancel()
        monitorJob?.cancel()
        closeConn()
        _playback.value = TizenPlayback.Idle
    }

    /** Forget the remembered TV (the user went back to the phone or picked another route). */
    fun forget() {
        current = null
    }

    /** Drops the detected TVs (they are stale once the sheet closes). */
    fun clearTargets() {
        detectJob?.cancel()
        _targets.value = emptyList()
    }
}
