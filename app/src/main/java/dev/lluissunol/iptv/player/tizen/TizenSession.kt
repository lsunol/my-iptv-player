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
import java.util.concurrent.atomic.AtomicBoolean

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
    /** Wait for `cast.ready` after `cast.hello` when `clients[]` shows no host. */
    val readyMs: Long = 2_000,
    val ackMs: Long = 3_000,
    /** Wait for the app to come up on the channel after the launch POST (which answers in ~5-6 s). */
    val launchMs: Long = 20_000,
    val pollMs: Long = 1_500,
    val pollTries: Int = 6
)

private const val SLICE_MS = 250L

private class TizenFailure(val text: UiText) : Exception()

private sealed interface Outcome {
    data object Ok : Outcome
    data class Error(val code: String?) : Outcome
}

/**
 * Sends a channel to the Open IPTV app on a Samsung TV (contract section 5).
 * Flow VERIFIED on a Samsung QE55QN95A (2026-12-08) through the channel route: the
 * channel connects without a TV prompt, `cast.hello` -> `cast.ready`, `cast.play` ->
 * `cast.ack` + `cast.status playing`. `GET /applications/<id>` reports `running:false`
 * even with the app open, so it only detects "installed". The cold-launch POST (slow,
 * ~5-6 s) has NOT been tried with the app closed. Never logs a stream URL.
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
    private var postJob: Job? = null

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

        // GET only tells whether the app is installed: its `running` flag is unreliable.
        try {
            when (http.get(TizenProtocol.appUrl(target.ip)).code) {
                404 -> throw TizenFailure(UiText.of(R.string.tizen_error_not_installed))
                200 -> Unit
                else -> throw noAck()
            }
        } catch (e: IOException) {
            DlnaLog.warn("tizen detect", e, target.ip)
            throw noAck()
        }

        val (channel, hostSeen) = connect(target.ip)
        if (channel == null) return coldLaunchWithoutChannel(target, payload)
        channel.send(TizenProtocol.hello()) // provokes cast.ready from an app already connected
        val hostThere = hostSeen || awaitReady(channel, timing.readyMs)
        if (hostThere) {
            DlnaLog.info("tizen send: via channel (app connected)")
            channel.send(TizenProtocol.play(payload))
            val o = awaitOutcome(channel, id, timing.ackMs) ?: run { closeConn(); throw noAck() }
            return channel to o
        }

        // Nobody on the channel: launch the app with the payload as the body. The POST
        // answers slowly (~5-6 s), so it runs beside the channel, which keeps listening.
        DlnaLog.info("tizen send: launch POST")
        val postFailed = AtomicBoolean(false)
        postJob?.cancel()
        postJob = scope.launch {
            try {
                val reply = http.post(TizenProtocol.appUrl(target.ip), payload)
                if (reply.code !in 200..299) {
                    DlnaLog.info("tizen launch: HTTP ${reply.code}")
                    postFailed.set(true)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                DlnaLog.warn("tizen launch", e, target.ip)
                postFailed.set(true)
            }
        }
        val outcome = awaitLaunch(channel, id, payload) { postFailed.get() }
        if (outcome == null) {
            closeConn()
            throw noAck()
        }
        return channel to outcome
    }

    /** No channel at all (ws and wss refused): POST and look at `running`, the only evidence left. */
    private suspend fun coldLaunchWithoutChannel(target: TizenTarget, payload: String): Pair<TizenChannel?, Outcome> {
        DlnaLog.info("tizen send: launch POST without channel")
        val reply = try {
            http.post(TizenProtocol.appUrl(target.ip), payload)
        } catch (e: IOException) {
            DlnaLog.warn("tizen launch", e, target.ip)
            throw noAck()
        }
        if (reply.code !in 200..299) {
            DlnaLog.info("tizen launch: HTTP ${reply.code}")
            throw noAck()
        }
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

    private fun noAck() = TizenFailure(UiText.of(R.string.tizen_error_no_ack))

    /**
     * Opens the channel (ws, then wss on failure or `unauthorized`). Second value: the
     * TV app is already on the channel (`cast.ready`, or `isHost` in `clients[]`).
     */
    private suspend fun connect(ip: String): Pair<TizenChannel?, Boolean> {
        closeConn()
        for (secure in listOf(false, true)) {
            val ch = connector.open(ip, secure) ?: continue
            var ready = false
            var ok = true
            try {
                withTimeoutOrNull(timing.connectMs) {
                    while (true) {
                        val ev = next(ch)
                        when (ev) {
                            is TizenEvent.Connect -> { ready = ready || ev.hostPresent; return@withTimeoutOrNull }
                            is TizenEvent.Ready -> { ready = true; return@withTimeoutOrNull }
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

    /** Waits up to [ms] for `cast.ready`. */
    private suspend fun awaitReady(ch: TizenChannel, ms: Long): Boolean =
        withTimeoutOrNull(ms) {
            while (true) {
                val ev = next(ch)
                if (ev == TizenEvent.Closed) return@withTimeoutOrNull false
                if (ev is TizenEvent.Ready) return@withTimeoutOrNull true
            }
            @Suppress("UNREACHABLE_CODE") false
        } == true

    /**
     * After the launch POST: waits up to [TizenTiming.launchMs] for `cast.ready` (then sends
     * `cast.play` with the same id) or for an ack that the POST already provoked.
     */
    private suspend fun awaitLaunch(ch: TizenChannel, id: String, payload: String, postFailed: () -> Boolean): Outcome? =
        withTimeoutOrNull(timing.launchMs) {
            var played = false
            var result: Outcome? = null
            while (result == null) {
                val ev = withTimeoutOrNull(SLICE_MS) { next(ch) }
                if (ev == null) {
                    if (postFailed() && !played) break
                    continue
                }
                if (ev == TizenEvent.Closed) break
                result = outcomeOf(ev, id)
                if (result == null && ev is TizenEvent.Ready && !played) {
                    played = true
                    DlnaLog.info("tizen send: ready after launch, cast.play")
                    ch.send(TizenProtocol.play(payload))
                }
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
        postJob?.cancel()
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

    /** Remembers [target] (picked before any channel) so the next channel goes to it. */
    fun remember(target: TizenTarget) {
        current = target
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
