package dev.lluissunol.iptv.player.dlna

import dev.lluissunol.iptv.R
import dev.lluissunol.iptv.i18n.UiText
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.IOException

internal sealed interface DlnaSearchState {
    data object Idle : DlnaSearchState
    data object Searching : DlnaSearchState
    data class Done(val devices: List<DlnaRenderer>, val error: UiText?) : DlnaSearchState
}

internal sealed interface DlnaPlayback {
    data object Idle : DlnaPlayback
    data class Sending(val device: DlnaRenderer) : DlnaPlayback
    data class Playing(val device: DlnaRenderer) : DlnaPlayback
    data class Paused(val device: DlnaRenderer) : DlnaPlayback
    data class Failed(val device: DlnaRenderer, val message: UiText) : DlnaPlayback
}

/**
 * App-wide DLNA control point: discovery plus the AVTransport session.
 * It owns its scope so the `Stop` sent when the player closes outlives the
 * composable. Only HTTP control is used: the TV downloads the stream itself.
 */
internal class DlnaSession(
    private val transport: DlnaTransport,
    private val discoverer: DlnaDiscoverer,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    private val pollMs: Long = 2_500,
    private val playRetryMs: Long = 800,
    private val now: () -> Long = System::currentTimeMillis
) {
    private val _search = MutableStateFlow<DlnaSearchState>(DlnaSearchState.Idle)
    val search: StateFlow<DlnaSearchState> = _search

    private val _playback = MutableStateFlow<DlnaPlayback>(DlnaPlayback.Idle)
    val playback: StateFlow<DlnaPlayback> = _playback

    /** The TV in use; kept after Stop so the next channel goes straight to it. */
    @Volatile
    var current: DlnaRenderer? = null
        private set

    @Volatile
    private var foreground = true
    private var searchJob: Job? = null
    private var sendJob: Job? = null
    private var pollJob: Job? = null
    private var playedAt = 0L

    // ---- discovery -------------------------------------------------------

    fun startSearch() {
        searchJob?.cancel()
        searchJob = scope.launch { searchNow() }
    }

    fun stopSearch() {
        searchJob?.cancel()
        if (_search.value is DlnaSearchState.Searching) _search.value = DlnaSearchState.Idle
    }

    suspend fun searchNow() {
        _search.value = DlnaSearchState.Searching
        try {
            val hits = discoverer.discover()
            val found = coroutineScope {
                hits.map { async { describe(it) } }.awaitAll().filterNotNull()
            }.distinctBy { it.id }
            _search.value = DlnaSearchState.Done(found, null)
        } catch (e: DlnaException) {
            _search.value = DlnaSearchState.Done(emptyList(), e.text)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            _search.value = DlnaSearchState.Done(emptyList(), UiText.of(R.string.dlna_error_unreachable))
        }
    }

    /** Applies the local-network rules; returns null for any device that breaks them. */
    private suspend fun describe(hit: SsdpHit): DlnaRenderer? {
        val location = hit.response.location
        val host = DeviceDescription.hostOf(location)
        if (host == null || host != hit.fromIp || !LocalNetwork.isLocalIpv4(host)) return null
        val xml = try { transport.fetch(location) } catch (_: IOException) { return null }
        val renderer = DeviceDescription.parse(xml, location) ?: return null
        if (DeviceDescription.hostOf(renderer.controlUrl) != host) return null
        val cm = renderer.connectionUrl?.takeIf { DeviceDescription.hostOf(it) == host }
            ?: return renderer.copy(connectionUrl = null)
        val sink = try {
            (call(cm, DeviceDescription.CONNECTION_MANAGER, "GetProtocolInfo", emptyList()) as? SoapResult.Ok)
                ?.values?.get("Sink")
        } catch (_: IOException) {
            null
        } catch (_: DlnaException) {
            null
        }
        return renderer.copy(
            connectionUrl = cm,
            sinkMimes = sink?.let(DlnaMedia::parseSinkMimes).orEmpty()
        )
    }

    // ---- playback --------------------------------------------------------

    fun send(device: DlnaRenderer, url: String, title: String) {
        sendJob?.cancel()
        sendJob = scope.launch { sendNow(device, url, title) }
    }

    suspend fun sendNow(device: DlnaRenderer, url: String, title: String) {
        pollJob?.cancel()
        current = device
        _playback.value = DlnaPlayback.Sending(device)
        try {
            val kind = DlnaMedia.classify(url) ?: throw DlnaException(UiText.of(R.string.cast_playback_format))
            // A previous item may still be playing; the TV's answer to Stop is irrelevant.
            try { av(device, "Stop") } catch (_: IOException) { } catch (_: DlnaException) { }

            var accepted = false
            for (mime in DlnaMedia.mimeCandidates(kind, device.sinkMimes)) {
                val didl = Didl.item(title, url, DlnaMedia.protocolInfo(mime))
                val r = av(device, "SetAVTransportURI", "CurrentURI" to url, "CurrentURIMetaData" to didl)
                if (r is SoapResult.Fault) {
                    if (r.code == 714) continue
                    throw faultError(r.code)
                }
                accepted = true
                break
            }
            if (!accepted) throw DlnaException(UiText.of(R.string.cast_playback_format))

            var play = av(device, "Play", "Speed" to "1")
            if (play is SoapResult.Fault && play.code == 701) {
                delay(playRetryMs)
                play = av(device, "Play", "Speed" to "1")
            }
            if (play is SoapResult.Fault) throw faultError(play.code)

            playedAt = now()
            _playback.value = DlnaPlayback.Playing(device)
            startPolling(device)
        } catch (e: DlnaException) {
            _playback.value = DlnaPlayback.Failed(device, e.text)
        } catch (e: CancellationException) {
            throw e
        } catch (_: IOException) {
            _playback.value = DlnaPlayback.Failed(device, UiText.of(R.string.dlna_error_unreachable))
        }
    }

    fun pause() {
        val d = (playback.value as? DlnaPlayback.Playing)?.device ?: return
        scope.launch {
            try {
                if (av(d, "Pause") is SoapResult.Ok) _playback.value = DlnaPlayback.Paused(d)
            } catch (_: Exception) { }
        }
    }

    fun resume() {
        val d = (playback.value as? DlnaPlayback.Paused)?.device ?: return
        scope.launch {
            try {
                if (av(d, "Play", "Speed" to "1") is SoapResult.Ok) _playback.value = DlnaPlayback.Playing(d)
            } catch (_: Exception) { }
        }
    }

    fun stop() {
        scope.launch { stopNow() }
    }

    suspend fun stopNow() {
        sendJob?.cancel()
        pollJob?.cancel()
        val d = current
        val active = _playback.value
        _playback.value = DlnaPlayback.Idle
        if (d != null && active !is DlnaPlayback.Idle) {
            try { av(d, "Stop") } catch (_: IOException) { } catch (_: DlnaException) { }
        }
    }

    /** Forget the remembered TV (used when the user switches to Cast). */
    fun forget() {
        current = null
    }

    /** Status polling pauses with the screen; coming back checks right away. */
    fun setForeground(value: Boolean) {
        foreground = value
        if (value) {
            val d = current
            if (d != null && _playback.value is DlnaPlayback.Playing) scope.launch { pollOnce(d) }
        }
    }

    // ---- polling ---------------------------------------------------------

    private var stoppedSeen = 0
    private var failures = 0

    private fun startPolling(device: DlnaRenderer) {
        stoppedSeen = 0
        failures = 0
        pollJob?.cancel()
        pollJob = scope.launch {
            while (isActive) {
                delay(pollMs)
                if (foreground && !pollOnce(device)) break
            }
        }
    }

    /** Returns false when polling should end (the session failed or was left). */
    internal suspend fun pollOnce(device: DlnaRenderer): Boolean {
        val state = _playback.value
        if (state !is DlnaPlayback.Playing && state !is DlnaPlayback.Paused) return false
        try {
            val r = av(device, "GetTransportInfo")
            val value = (r as? SoapResult.Ok)?.values?.get("CurrentTransportState")
            if (value == null) return failed(device)
            failures = 0
            when (value) {
                "STOPPED", "NO_MEDIA_PRESENT" -> {
                    if (++stoppedSeen >= 2) {
                        val early = now() - playedAt < EARLY_STOP_MS
                        _playback.value = DlnaPlayback.Failed(
                            device,
                            UiText.of(if (early) R.string.cast_playback_load else R.string.dlna_error_stopped)
                        )
                        return false
                    }
                }
                "PAUSED_PLAYBACK", "PAUSED_RECORDING" -> { stoppedSeen = 0; _playback.value = DlnaPlayback.Paused(device) }
                else -> { stoppedSeen = 0; _playback.value = DlnaPlayback.Playing(device) }
            }
            return true
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            return failed(device)
        }
    }

    private fun failed(device: DlnaRenderer): Boolean {
        if (++failures < 3) return true
        _playback.value = DlnaPlayback.Failed(device, UiText.of(R.string.dlna_error_unreachable))
        return false
    }

    // ---- SOAP ------------------------------------------------------------

    private suspend fun av(device: DlnaRenderer, action: String, vararg args: Pair<String, String>): SoapResult =
        call(device.controlUrl, DeviceDescription.AV_TRANSPORT, action, listOf("InstanceID" to "0") + args)

    private suspend fun call(
        url: String,
        service: String,
        action: String,
        args: List<Pair<String, String>>
    ): SoapResult {
        val reply = transport.post(url, Soap.soapActionHeader(service, action), Soap.envelope(service, action, args))
        if (reply.code == 401 || reply.code == 403) throw DlnaException(UiText.of(R.string.dlna_error_rejected))
        return Soap.parse(reply.body, reply.code in 200..299)
    }

    private fun faultError(code: Int?): DlnaException = DlnaException(
        when (code) {
            606 -> UiText.of(R.string.dlna_error_rejected)
            714 -> UiText.of(R.string.cast_playback_format)
            716 -> UiText.of(R.string.cast_playback_load)
            else -> UiText.of(R.string.dlna_error_command, code ?: 0)
        }
    )

    private companion object {
        const val EARLY_STOP_MS = 10_000L
    }
}
