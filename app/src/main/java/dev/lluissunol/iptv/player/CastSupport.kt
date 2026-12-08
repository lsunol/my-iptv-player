package dev.lluissunol.iptv.player

import android.content.Context
import androidx.media3.cast.Cast
import androidx.media3.cast.CastPlayer
import androidx.media3.cast.RemoteCastPlayer
import androidx.media3.common.MimeTypes
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import dev.lluissunol.iptv.R
import dev.lluissunol.iptv.i18n.UiText
import dev.lluissunol.iptv.player.dlna.DlnaKind
import dev.lluissunol.iptv.player.dlna.DlnaMedia

/**
 * MIME type to hand to a receiver for [url], or null when the default Cast
 * receiver cannot play it. Only HLS and MP4 are castable: the default receiver
 * has no MPEG-TS demuxer for raw `.ts` and an extension-less URL is a guess.
 * The query string is ignored so Xtream-style `...m3u8?token=` still matches.
 */
internal fun castMimeType(url: String): String? = when (DlnaMedia.classify(url)) {
    DlnaKind.HLS -> MimeTypes.APPLICATION_M3U8
    DlnaKind.MP4 -> MimeTypes.VIDEO_MP4
    else -> null
}

internal fun isCastable(url: String): Boolean = castMimeType(url) != null

/** Message for a playback failure that happened while the TV was the output. */
internal fun castPlaybackMessage(castable: Boolean): UiText =
    if (castable) UiText.of(R.string.cast_playback_load) else UiText.of(R.string.cast_playback_format)

/**
 * Starts Cast initialisation (asynchronous, off the main thread inside Media3)
 * and returns a player that moves playback between [local] and the TV, or
 * [local] itself when Cast cannot be used (no Google Play Services, init
 * failure). Never throws.
 */
@androidx.annotation.OptIn(UnstableApi::class)
internal fun createCastAwarePlayer(context: Context, local: Player): Player = try {
    val cast = Cast.getSingletonInstance(context.applicationContext)
    if (cast.needsInitialization()) cast.initialize()
    CastPlayer.Builder(context.applicationContext)
        .setLocalPlayer(local)
        .setTransferCallback(IptvTransferCallback)
        .build()
} catch (_: Exception) {
    local
}

/** Ends the Cast session and stops the receiver app, so the phone takes over. */
@androidx.annotation.OptIn(UnstableApi::class)
internal fun endCastSession(context: Context) {
    runCatching { Cast.getSingletonInstance(context.applicationContext).endCurrentSession(true) }
}

/** Name of the TV currently receiving, if any. */
@androidx.annotation.OptIn(UnstableApi::class)
internal fun castDeviceName(context: Context): String? = runCatching {
    Cast.getSingletonInstance(context.applicationContext)
        .currentCastSession?.castDevice?.friendlyName
}.getOrNull()

/**
 * Never sends the receiver something it cannot play, and never wipes the local
 * player when the TV had nothing to hand back.
 */
@androidx.annotation.OptIn(UnstableApi::class)
private object IptvTransferCallback : CastPlayer.TransferCallback {
    override fun transferState(sourcePlayer: Player, targetPlayer: Player) {
        if (targetPlayer is RemoteCastPlayer) {
            val uri = sourcePlayer.currentMediaItem?.localConfiguration?.uri?.toString()
            if (uri == null || !isCastable(uri)) return
        } else if (sourcePlayer is RemoteCastPlayer && sourcePlayer.mediaItemCount == 0) {
            return
        }
        CastPlayer.TransferCallback.DEFAULT.transferState(sourcePlayer, targetPlayer)
    }
}

/**
 * Keeps [destination] in step with the Cast session: a started or resumed
 * session makes that TV the destination, an ended one clears it. Never throws
 * (no Play Services means no sessions). Returns a function that unregisters.
 */
@androidx.annotation.OptIn(UnstableApi::class)
internal fun observeCastSessions(context: Context, destination: TvDestination): () -> Unit {
    val cast = try {
        Cast.getSingletonInstance(context.applicationContext).also { if (it.needsInitialization()) it.initialize() }
    } catch (_: Exception) {
        return {}
    }
    fun started(session: com.google.android.gms.cast.framework.CastSession) {
        val name = runCatching { session.castDevice?.friendlyName }.getOrNull().orEmpty()
        destination.activate(TvKind.CAST, name)
    }
    val listener = object : com.google.android.gms.cast.framework.SessionManagerListener<com.google.android.gms.cast.framework.CastSession> {
        override fun onSessionStarting(session: com.google.android.gms.cast.framework.CastSession) = Unit
        override fun onSessionStarted(session: com.google.android.gms.cast.framework.CastSession, sessionId: String) = started(session)
        override fun onSessionStartFailed(session: com.google.android.gms.cast.framework.CastSession, error: Int) = Unit
        override fun onSessionEnding(session: com.google.android.gms.cast.framework.CastSession) = Unit
        override fun onSessionEnded(session: com.google.android.gms.cast.framework.CastSession, error: Int) =
            destination.clear(TvKind.CAST)
        override fun onSessionResuming(session: com.google.android.gms.cast.framework.CastSession, sessionId: String) = Unit
        override fun onSessionResumed(session: com.google.android.gms.cast.framework.CastSession, wasSuspended: Boolean) = started(session)
        override fun onSessionResumeFailed(session: com.google.android.gms.cast.framework.CastSession, error: Int) = Unit
        override fun onSessionSuspended(session: com.google.android.gms.cast.framework.CastSession, reason: Int) = Unit
    }
    runCatching { cast.addSessionManagerListener(listener) }
    runCatching { cast.currentCastSession?.let { started(it) } }
    return { runCatching { cast.removeSessionManagerListener(listener) } }
}
