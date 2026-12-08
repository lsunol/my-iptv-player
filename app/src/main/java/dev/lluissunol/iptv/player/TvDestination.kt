package dev.lluissunol.iptv.player

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update

/** How the active TV is reached. */
internal enum class TvKind { CAST, DLNA, TIZEN }

/** The TV that the next channel goes to, as the UI shows it. */
internal data class ActiveTvTarget(val kind: TvKind, val name: String)

/**
 * The single "where does playback go" state for the UI, over the three
 * sessions (Cast, DLNA, Samsung app). It lives in the Application, so rotation
 * and a language change never lose it. No target means the phone.
 *
 * Pure Kotlin: the sessions are reached only through the three stop callbacks,
 * which the Application wires to `endCastSession`, `DlnaSession.stop/forget`
 * and `TizenSession.stop/forget`.
 */
internal class TvDestination(
    private val stopCast: () -> Unit,
    private val stopDlna: () -> Unit,
    private val stopTizen: () -> Unit
) {
    private val _active = MutableStateFlow<ActiveTvTarget?>(null)
    val active: StateFlow<ActiveTvTarget?> = _active

    private val _stripDismissed = MutableStateFlow(false)

    /** True once the user closed the "Sending to" strip; any new destination shows it again. */
    val stripDismissed: StateFlow<Boolean> = _stripDismissed

    /** A TV became the destination. The strip comes back only if the target changed. */
    fun activate(kind: TvKind, name: String) {
        val next = ActiveTvTarget(kind, name)
        var changed = false
        _active.update { prev ->
            changed = prev != next
            next
        }
        if (changed) _stripDismissed.value = false
    }

    /** The session ended by itself (not by the user); nothing to stop. */
    fun clear(kind: TvKind) {
        _active.update { if (it?.kind == kind) null else it }
    }

    fun dismissStrip() {
        _stripDismissed.value = true
    }

    /**
     * Stops whatever session is active and forgets the remembered TV, so the
     * phone is the destination again. Every session is asked, active or not:
     * stopping an idle one is a no-op, and a stale one (a failed send, a Cast
     * session this state missed) is cleaned up too. Returns the target that
     * was active, if any.
     */
    fun stopAndForget(): ActiveTvTarget? {
        val previous = _active.value
        stopCast()
        stopDlna()
        stopTizen()
        _active.value = null
        return previous
    }
}
