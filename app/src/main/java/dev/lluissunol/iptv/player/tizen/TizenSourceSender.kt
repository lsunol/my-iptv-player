package dev.lluissunol.iptv.player.tizen

import dev.lluissunol.iptv.R
import dev.lluissunol.iptv.data.model.PlaylistConfig
import dev.lluissunol.iptv.i18n.UiText
import dev.lluissunol.iptv.player.dlna.DlnaException
import dev.lluissunol.iptv.player.dlna.DlnaLog
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.IOException

/** Steps of "send this list to the TV" (contract section 2b). */
internal sealed interface SourceSendPhase {
    data object Connecting : SourceSendPhase
    /** The TV shows its confirmation dialog: the user has to press OK on the remote. */
    data object ConfirmOnTv : SourceSendPhase
    data class Done(val updated: Boolean) : SourceSendPhase
    data object Declined : SourceSendPhase
    data class Failed(val message: UiText) : SourceSendPhase
}

internal data class TizenSourceTiming(
    val connectMs: Long = 4_000,
    val readyMs: Long = 2_000,
    /** App closed: wait for it to come up on the channel after the launch POST. */
    val launchMs: Long = 20_000,
    val ackMs: Long = 3_000,
    /** The user has to pick up the remote: wait long for the final status. */
    val confirmMs: Long = 120_000
)

/**
 * Sends one saved list (M3U URL or Xtream account) to the Open IPTV app on a Samsung
 * TV with `cast.source`. Uses its own short-lived channel connection, separate from
 * playback ([TizenSession]), and closes it when done. The payload carries the
 * credentials: it goes only over the channel (never in the launch POST, whose body is
 * `{}`), addressed to the TV app's client id when known, and is never logged.
 */
internal class TizenSourceSender(
    private val http: TizenHttp,
    private val connector: TizenConnector,
    private val timing: TizenSourceTiming = TizenSourceTiming(),
    private val newId: () -> String = TizenProtocol::newId
) {
    private class Fail(val text: UiText) : Exception()

    /**
     * Runs on [Dispatchers.IO] whatever the caller (the ViewModel calls it from Main): the
     * HTTP body is read after the call resumes, and Android forbids network on Main.
     */
    suspend fun send(target: TizenTarget, list: PlaylistConfig, onPhase: (SourceSendPhase) -> Unit): SourceSendPhase =
        withContext(Dispatchers.IO) { sendOnIo(target, list, onPhase) }

    private suspend fun sendOnIo(target: TizenTarget, list: PlaylistConfig, onPhase: (SourceSendPhase) -> Unit): SourceSendPhase {
        val result = try {
            run(target, list, onPhase)
        } catch (e: Fail) {
            SourceSendPhase.Failed(e.text)
        } catch (e: DlnaException) {
            SourceSendPhase.Failed(e.text)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            DlnaLog.warn("tizen source", e, target.ip)
            SourceSendPhase.Failed(noAnswer())
        }
        onPhase(result)
        return result
    }

    private suspend fun run(target: TizenTarget, list: PlaylistConfig, onPhase: (SourceSendPhase) -> Unit): SourceSendPhase {
        val id = newId()
        val payload = TizenProtocol.sourcePayload(id, list)
            ?: throw Fail(UiText.of(R.string.tizen_source_error_incomplete))
        onPhase(SourceSendPhase.Connecting)
        val appUrl = TizenProtocol.appUrl(target.ip)
        try {
            when (http.get(appUrl).code) {
                404 -> throw Fail(UiText.of(R.string.tizen_error_not_installed))
                200 -> Unit
                else -> throw Fail(noAnswer())
            }
        } catch (e: IOException) {
            DlnaLog.warn("tizen source detect", e, target.ip)
            throw Fail(noAnswer())
        }
        val ch = open(target.ip) ?: throw Fail(noAnswer())
        try {
            ch.send(TizenProtocol.hello())
            var ready = awaitReady(ch, timing.readyMs)
            if (ready == null) {
                // App not on the channel: launch it with an empty body, then wait for cast.ready.
                DlnaLog.info("tizen source: launch POST")
                ready = coroutineScope {
                    val post = launch {
                        try {
                            http.post(appUrl, "{}")
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            DlnaLog.warn("tizen source launch", e, target.ip)
                        }
                    }
                    val r = awaitReady(ch, timing.launchMs)
                    post.cancel()
                    r
                }
            }
            if (ready == null) throw Fail(noAnswer())

            // Addressed to the TV app only; once more as broadcast if that gets no answer.
            val routes = listOfNotNull(ready.from, "broadcast").distinct()
            var ack: TizenEvent.Ack? = null
            for (to in routes) {
                if (!ch.send(TizenProtocol.source(payload, to))) break
                ack = awaitAck(ch, id, timing.ackMs)
                if (ack != null) {
                    DlnaLog.info("tizen source: ack via ${if (to == "broadcast") "broadcast" else "client id"}")
                    break
                }
            }
            // An older TV app ignores cast.source silently.
            if (ack == null) throw Fail(UiText.of(R.string.tizen_source_error_unsupported))
            if (!ack.ok) {
                DlnaLog.info("tizen source: rejected (${TizenProtocol.safeCode(ack.code)})")
                return SourceSendPhase.Failed(TizenProtocol.sourceMessage(ack.code))
            }
            onPhase(SourceSendPhase.ConfirmOnTv)
            val st = awaitStatus(ch, id, timing.confirmMs)
                ?: throw Fail(UiText.of(R.string.tizen_source_error_no_answer))
            DlnaLog.info("tizen source: ${TizenProtocol.safeCode(st.state)}")
            return when (st.state) {
                "added" -> SourceSendPhase.Done(updated = false)
                "updated" -> SourceSendPhase.Done(updated = true)
                "declined" -> SourceSendPhase.Declined
                else -> SourceSendPhase.Failed(TizenProtocol.sourceMessage(st.code))
            }
        } finally {
            ch.close()
        }
    }

    private fun noAnswer() = UiText.of(R.string.tizen_error_no_ack)

    /** ws, then wss when refused or `unauthorized`. A silent connect is accepted (see [TizenSession]). */
    private suspend fun open(ip: String): TizenChannel? {
        for (secure in listOf(false, true)) {
            val ch = connector.open(ip, secure) ?: continue
            var ok = true
            try {
                withTimeoutOrNull(timing.connectMs) {
                    while (true) {
                        when (next(ch)) {
                            is TizenEvent.Connect, is TizenEvent.Ready -> return@withTimeoutOrNull
                            TizenEvent.Unauthorized, TizenEvent.Closed -> { ok = false; return@withTimeoutOrNull }
                            else -> Unit
                        }
                    }
                }
            } catch (t: Throwable) {
                ch.close()
                throw t
            }
            if (ok) return ch
            ch.close()
        }
        return null
    }

    private suspend fun next(ch: TizenChannel): TizenEvent {
        val text = ch.incoming.receiveCatching().getOrNull() ?: return TizenEvent.Closed
        return TizenProtocol.parseEvent(text)
    }

    private suspend fun awaitReady(ch: TizenChannel, ms: Long): TizenEvent.Ready? =
        withTimeoutOrNull(ms) {
            var r: TizenEvent.Ready? = null
            while (r == null) {
                when (val ev = next(ch)) {
                    TizenEvent.Closed -> return@withTimeoutOrNull null
                    is TizenEvent.Ready -> r = ev
                    else -> Unit
                }
            }
            r
        }

    private suspend fun awaitAck(ch: TizenChannel, id: String, ms: Long): TizenEvent.Ack? =
        withTimeoutOrNull(ms) {
            var r: TizenEvent.Ack? = null
            while (r == null) {
                val ev = next(ch)
                if (ev == TizenEvent.Closed) return@withTimeoutOrNull null
                if (ev is TizenEvent.Ack && (ev.id == id || (!ev.ok && ev.id.isEmpty()))) r = ev
            }
            r
        }

    private suspend fun awaitStatus(ch: TizenChannel, id: String, ms: Long): TizenEvent.SourceStatus? =
        withTimeoutOrNull(ms) {
            var r: TizenEvent.SourceStatus? = null
            while (r == null) {
                val ev = next(ch)
                if (ev == TizenEvent.Closed) return@withTimeoutOrNull null
                if (ev is TizenEvent.SourceStatus && ev.id == id) r = ev
            }
            r
        }
}
