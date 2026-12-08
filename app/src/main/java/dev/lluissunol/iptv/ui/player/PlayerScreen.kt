package dev.lluissunol.iptv.ui.player

import dev.lluissunol.iptv.i18n.UiText
import dev.lluissunol.iptv.i18n.asString
import android.widget.Toast
import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Fullscreen
import androidx.compose.material.icons.filled.FullscreenExit
import androidx.compose.material.icons.filled.VolumeOff
import androidx.compose.material.icons.filled.VolumeUp
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.material3.Button
import androidx.compose.runtime.CompositionLocalProvider
import android.view.View
import androidx.media3.common.DeviceInfo
import androidx.media3.common.MediaMetadata
import dev.lluissunol.iptv.player.castDeviceName
import dev.lluissunol.iptv.player.castMimeType
import dev.lluissunol.iptv.player.castPlaybackMessage
import dev.lluissunol.iptv.player.createCastAwarePlayer
import dev.lluissunol.iptv.player.TvKind
import dev.lluissunol.iptv.player.endCastSession
import dev.lluissunol.iptv.player.isCastable
import dev.lluissunol.iptv.OpenTvApplication
import dev.lluissunol.iptv.player.TvProtocol
import dev.lluissunol.iptv.player.dlna.DlnaMedia
import dev.lluissunol.iptv.player.dlna.DlnaPlayback
import dev.lluissunol.iptv.player.dlna.DlnaRenderer
import dev.lluissunol.iptv.player.tizen.TizenPlayback
import dev.lluissunol.iptv.player.tizen.TizenRequest
import dev.lluissunol.iptv.player.tizen.TizenTarget
import androidx.compose.runtime.collectAsState
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.PlayerView
import dev.lluissunol.iptv.R
import kotlinx.coroutines.delay
import dev.lluissunol.iptv.data.model.Channel
import dev.lluissunol.iptv.player.userMessage
import dev.lluissunol.iptv.ui.playlist.localizedName

private const val ORIENTATION_RELEASE_DELAY_MS = 700L

/** Maps a remembered [Configuration] orientation back to a request code. */
private fun restoreOrientation(orientation: Int): Int = when (orientation) {
    Configuration.ORIENTATION_LANDSCAPE -> ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
    Configuration.ORIENTATION_PORTRAIT -> ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
    else -> ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
}

@androidx.annotation.OptIn(UnstableApi::class)
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PlayerScreen(
    channel: Channel,
    muted: Boolean,
    onToggleMute: () -> Unit,
    onBack: () -> Unit
) {
    val context = LocalContext.current
    val activity = context.findActivity()
    val configuration = LocalConfiguration.current
    var playbackError by remember { mutableStateOf<UiText?>(null) }
    var isFullscreen by rememberSaveable { mutableStateOf(false) }
    // Mirrors PlayerView's own auto-hiding controller so the Compose overlays
    // (mute/exit/cast row, muted badge) appear and disappear with it.
    var controlsVisible by remember { mutableStateOf(true) }
    val playerViewHolder = remember { arrayOfNulls<PlayerView>(1) }
    var isCasting by remember { mutableStateOf(false) }
    var castDevice by remember { mutableStateOf<String?>(null) }
    val destination = remember { (context.applicationContext as OpenTvApplication).tvDestination }
    val activeTv by destination.active.collectAsState()
    val dlna = remember { (context.applicationContext as OpenTvApplication).dlnaSession }
    val dlnaState by dlna.playback.collectAsState()
    val dlnaDevice = when (val st = dlnaState) {
        is DlnaPlayback.Sending -> st.device
        is DlnaPlayback.Playing -> st.device
        is DlnaPlayback.Paused -> st.device
        else -> null
    }
    val dlnaFailed = dlnaState as? DlnaPlayback.Failed
    val tizen = remember { (context.applicationContext as OpenTvApplication).tizenSession }
    val tizenState by tizen.playback.collectAsState()
    val tizenTarget = when (val st = tizenState) {
        is TizenPlayback.Sending -> st.target
        is TizenPlayback.Playing -> st.target
        else -> null
    }
    val tizenFailed = tizenState as? TizenPlayback.Failed
    val isOnTv = isCasting || dlnaDevice != null || tizenTarget != null
    var sheetOpen by remember { mutableStateOf(false) }
    var preferDlna by remember { mutableStateOf(false) }
    // Set when Cast failed to load, which earns the "Try over DLNA" offer.
    var castLoadFailed by remember { mutableStateOf(false) }

    val exoPlayer = remember(channel.id) {
        val dataSourceFactory = DefaultHttpDataSource.Factory()
            .setUserAgent("OpenIPTV/0.1 (Android)")
            .setConnectTimeoutMs(20_000)
            .setReadTimeoutMs(45_000)
            .setAllowCrossProtocolRedirects(true)

        ExoPlayer.Builder(context)
            .setMediaSourceFactory(DefaultMediaSourceFactory(dataSourceFactory))
            .build()
            .apply {
                // `mute()` scales this player's own output to 0. It is not
                // `setDeviceVolume`/`setDeviceMuted`: the phone's volume and any
                // other app playing audio are left completely alone. Applied
                // here, before `prepare()`, so a muted channel never blips.
                if (muted) mute()
            }
    }

    // Wraps the local player so playback can move to a TV. Falls back to the
    // local player itself when Cast is unavailable (e.g. no Play Services).
    val player: Player = remember(exoPlayer) { createCastAwarePlayer(context, exoPlayer) }

    // Covers toggles after creation; the factory above covers creation itself,
    // which is why the player must never be rebuilt just because `muted` changed.
    // Applied to the local player only: while casting, the TV's own volume
    // rules and the badge/button are hidden; the saved choice is untouched.
    LaunchedEffect(exoPlayer, muted) {
        if (muted) exoPlayer.mute() else exoPlayer.unmute()
    }

    DisposableEffect(player) {
        fun syncCasting() {
            val remote = player.deviceInfo.playbackType == DeviceInfo.PLAYBACK_TYPE_REMOTE
            if (remote && !isCasting) {
                castDevice = castDeviceName(context)
                isFullscreen = false
            }
            isCasting = remote
        }
        syncCasting()
        val listener = object : Player.Listener {
            override fun onPlayerError(error: PlaybackException) {
                playbackError = if (isCasting) {
                    castLoadFailed = true
                    castPlaybackMessage(isCastable(channel.url))
                } else {
                    error.userMessage()
                }
            }

            override fun onDeviceInfoChanged(deviceInfo: DeviceInfo) {
                syncCasting()
            }
        }
        player.addListener(listener)
        onDispose {
            player.removeListener(listener)
            // stop() first: it also halts the TV; the Cast session itself stays
            // open for the next channel.
            player.stop()
            player.release()
            if (player !== exoPlayer) exoPlayer.release()
        }
    }

    // Back on the phone after casting: resume if the local player was left idle.
    var wasCasting by remember { mutableStateOf(false) }
    LaunchedEffect(isCasting) {
        if (wasCasting && !isCasting && exoPlayer.playbackState == Player.STATE_IDLE &&
            exoPlayer.mediaItemCount > 0
        ) {
            playbackError = null
            exoPlayer.prepare()
            exoPlayer.playWhenReady = true
        }
        wasCasting = isCasting
    }

    // Phone takes over again after DLNA: the local player was stopped (not
    // paused) to free the provider connection, so prepare it again.
    fun watchOnPhone() {
        // One shared action (also behind the list screens' strip): stops Cast,
        // DLNA and the TV app, forgets the TV, and explains the TV app's Back hint.
        stopSendingToTv(context, destination)
        playbackError = null
        if (!isCasting && exoPlayer.mediaItemCount > 0) {
            exoPlayer.prepare()
            exoPlayer.playWhenReady = true
        }
    }

    fun sendToDlna(target: DlnaRenderer) {
        if (isCasting) endCastSession(context)
        playbackError = null
        castLoadFailed = false
        exoPlayer.stop()
        isFullscreen = false
        destination.activate(TvKind.DLNA, target.name)
        dlna.send(target, channel.url, channel.name)
    }

    fun sendToTizen(target: TizenTarget) {
        if (isCasting) endCastSession(context)
        dlna.forget()
        dlna.stop()
        playbackError = null
        castLoadFailed = false
        exoPlayer.stop()
        isFullscreen = false
        destination.activate(TvKind.TIZEN, target.name)
        tizen.send(target, TizenRequest.of(channel))
    }

    // Leaving the screen stops the TV; the chosen TV is remembered in memory.
    DisposableEffect(Unit) { onDispose { dlna.stop(); tizen.stop() } }

    LaunchedEffect(channel.id) {
        playbackError = null
        val item = MediaItem.Builder()
            .setUri(channel.url)
            .setMediaId(channel.id)
            .setMediaMetadata(MediaMetadata.Builder().setTitle(channel.name).build())
            .apply { castMimeType(channel.url)?.let { setMimeType(it) } }
            .build()
        player.setMediaItem(item)
        val rememberedTizen = tizen.current
        val remembered = dlna.current
        if (rememberedTizen != null && !isCasting) {
            sendToTizen(rememberedTizen)
        } else if (remembered != null && !isCasting && DlnaMedia.classify(channel.url) != null) {
            // Same TV as the previous channel: skip local playback entirely.
            sendToDlna(remembered)
        } else {
            player.prepare()
            player.playWhenReady = true
        }
    }

    LifecycleEventEffect(Lifecycle.Event.ON_STOP) {
        // Only the local output pauses; a TV keeps playing with the phone locked.
        dlna.setForeground(false)
        if (!isCasting && dlnaDevice == null && tizenTarget == null) player.pause()
    }
    LifecycleEventEffect(Lifecycle.Event.ON_START) { dlna.setForeground(true) }

    // Entering fullscreen forces the controls up so the overlays are visible.
    LaunchedEffect(isFullscreen) {
        if (isFullscreen) playerViewHolder[0]?.showController()
    }

    // Entering fullscreen forces the window to landscape. On some OEM builds
    // (observed on One UI) that request also rewrites the system's user rotation,
    // so handing control back with SCREEN_ORIENTATION_UNSPECIFIED leaves the
    // whole app stuck in landscape once fullscreen is exited. Remember the
    // orientation in use beforehand and restore it explicitly instead.
    val orientationBeforeFullscreen =
        remember { intArrayOf(Configuration.ORIENTATION_UNDEFINED) }

    DisposableEffect(activity, isFullscreen) {
        if (activity != null) {
            if (isFullscreen) {
                if (orientationBeforeFullscreen[0] == Configuration.ORIENTATION_UNDEFINED) {
                    orientationBeforeFullscreen[0] = configuration.orientation
                }
                activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
                hideSystemBars(activity)
            } else {
                val previous = orientationBeforeFullscreen[0]
                orientationBeforeFullscreen[0] = Configuration.ORIENTATION_UNDEFINED
                activity.requestedOrientation = restoreOrientation(previous)
                showSystemBars(activity)
            }
        }
        onDispose {
            if (activity != null) {
                activity.requestedOrientation = restoreOrientation(orientationBeforeFullscreen[0])
                showSystemBars(activity)
            }
        }
    }

    // Restoring the orientation explicitly holds the display in place long enough
    // for the system to settle; after that, hand orientation back to the user so a
    // device with auto-rotate enabled can still be turned while watching.
    LaunchedEffect(activity, isFullscreen) {
        if (activity != null && !isFullscreen) {
            delay(ORIENTATION_RELEASE_DELAY_MS)
            activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
    }

    LaunchedEffect(activity, configuration.orientation, isFullscreen) {
        if (activity != null && isFullscreen) hideSystemBars(activity)
    }

    BackHandler {
        if (isFullscreen) {
            isFullscreen = false
        } else {
            onBack()
        }
    }

    Scaffold(
        contentWindowInsets = if (isFullscreen) {
            WindowInsets(0, 0, 0, 0)
        } else {
            WindowInsets.systemBars
        },
        topBar = {
            if (!isFullscreen) {
                TopAppBar(
                    title = {
                        Column {
                            Text(
                                text = localizedName(channel.name),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            channel.group?.let {
                                Text(
                                    text = it,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                        }
                    },
                    navigationIcon = {
                        IconButton(onClick = onBack) {
                            Icon(
                                imageVector = Icons.AutoMirrored.Filled.ArrowBack,
                                contentDescription = stringResource(R.string.back)
                            )
                        }
                    },
                    actions = {
                        SendToTvButton(active = isOnTv, onClick = { preferDlna = false; sheetOpen = true })
                        if (!isOnTv) MuteButton(muted = muted, onToggle = onToggleMute)
                        IconButton(onClick = { isFullscreen = true }) {
                            Icon(
                                imageVector = Icons.Default.Fullscreen,
                                contentDescription = stringResource(R.string.fullscreen)
                            )
                        }
                    }
                )
            }
        }
    ) { padding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .background(Color.Black)
        ) {
            AndroidView(
                factory = { ctx ->
                    PlayerView(ctx).apply {
                        useController = true
                        keepScreenOn = true
                        setShowBuffering(PlayerView.SHOW_BUFFERING_WHEN_PLAYING)
                        this.player = player
                        setControllerVisibilityListener(
                            PlayerView.ControllerVisibilityListener { visibility ->
                                controlsVisible = visibility == View.VISIBLE
                            }
                        )
                        controlsVisible = isControllerFullyVisible
                        playerViewHolder[0] = this
                    }
                },
                update = { view -> view.player = player },
                onRelease = {
                    it.setControllerVisibilityListener(null as PlayerView.ControllerVisibilityListener?)
                    playerViewHolder[0] = null
                },
                modifier = Modifier.fillMaxSize()
            )

            // Silence is deliberate, so it must never look like a broken stream:
            // a badge stays on screen for as long as the player is muted.
            if (muted && !isOnTv && (!isFullscreen || controlsVisible)) {
                MutedBadge(
                    modifier = Modifier
                        .align(Alignment.TopStart)
                        .padding(12.dp)
                )
            }

            if (isCasting) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.6f)),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text = stringResource(R.string.cast_playing_on, castDevice.orEmpty()),
                        color = Color.White,
                        style = MaterialTheme.typography.titleMedium,
                        textAlign = TextAlign.Center
                    )
                }
            }

            if (dlnaDevice != null) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.6f)),
                    contentAlignment = Alignment.Center
                ) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        val sending = dlnaState is DlnaPlayback.Sending
                        Text(
                            text = stringResource(
                                if (sending) R.string.dlna_sending_to else R.string.cast_playing_on,
                                dlnaDevice.name
                            ),
                            color = Color.White,
                            style = MaterialTheme.typography.titleMedium,
                            textAlign = TextAlign.Center
                        )
                        if (!sending) {
                            val paused = dlnaState is DlnaPlayback.Paused
                            TextButton(onClick = { if (paused) dlna.resume() else dlna.pause() }) {
                                Text(
                                    stringResource(if (paused) R.string.dlna_resume else R.string.dlna_pause),
                                    color = Color.White
                                )
                            }
                        }
                        TextButton(onClick = { watchOnPhone() }) {
                            Text(stringResource(R.string.cast_watch_on_phone), color = Color.White)
                        }
                    }
                }
            }

            if (tizenTarget != null) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.6f)),
                    contentAlignment = Alignment.Center
                ) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(
                            text = stringResource(
                                if (tizenState is TizenPlayback.Sending) R.string.dlna_sending_to else R.string.cast_playing_on,
                                tizenTarget.name
                            ),
                            color = Color.White,
                            style = MaterialTheme.typography.titleMedium,
                            textAlign = TextAlign.Center
                        )
                        TextButton(onClick = { watchOnPhone() }) {
                            Text(stringResource(R.string.cast_watch_on_phone), color = Color.White)
                        }
                    }
                }
            }

            AnimatedVisibility(
                visible = isFullscreen && controlsVisible,
                enter = fadeIn(),
                exit = fadeOut(),
                modifier = Modifier.align(Alignment.TopEnd)
            ) {
                Row(
                    modifier = Modifier.padding(12.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    CompositionLocalProvider(LocalContentColor provides Color.White) {
                        SendToTvButton(
                            active = isOnTv,
                            onClick = { preferDlna = false; sheetOpen = true },
                            modifier = Modifier.background(
                                Color.Black.copy(alpha = 0.45f),
                                CircleShape
                            )
                        )
                    }
                    if (!isOnTv) {
                        MuteButton(
                            muted = muted,
                            onToggle = {
                                onToggleMute()
                                playerViewHolder[0]?.showController()
                            },
                            modifier = Modifier.background(
                                Color.Black.copy(alpha = 0.45f),
                                CircleShape
                            ),
                            tint = Color.White
                        )
                    }
                    IconButton(
                        onClick = { isFullscreen = false },
                        modifier = Modifier.background(
                            Color.Black.copy(alpha = 0.45f),
                            CircleShape
                        )
                    ) {
                        Icon(
                            imageVector = Icons.Default.FullscreenExit,
                            contentDescription = stringResource(R.string.exit_fullscreen),
                            tint = Color.White
                        )
                    }
                }
            }

            (playbackError ?: dlnaFailed?.message ?: tizenFailed?.message)?.let { message ->
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.78f))
                        .padding(24.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(
                            text = message.asString(),
                            color = Color.White,
                            textAlign = TextAlign.Center,
                            style = MaterialTheme.typography.bodyLarge
                        )
                        Spacer(Modifier.height(16.dp))
                        Button(
                            onClick = {
                                playbackError = null
                                if (dlnaFailed != null) {
                                    dlna.send(dlnaFailed.device, channel.url, channel.name)
                                } else if (tizenFailed != null) {
                                    tizen.send(tizenFailed.target, TizenRequest.of(channel))
                                } else {
                                    player.prepare()
                                    player.playWhenReady = true
                                }
                            }
                        ) {
                            Text(stringResource(R.string.retry))
                        }
                        // Never automatic: the user decides to switch protocol.
                        if (isCasting && castLoadFailed && DlnaMedia.classify(channel.url) != null) {
                            TextButton(
                                onClick = {
                                    playbackError = null
                                    preferDlna = true
                                    sheetOpen = true
                                }
                            ) {
                                Text(stringResource(R.string.send_to_tv_try_dlna), color = Color.White)
                            }
                        }
                        if (dlnaFailed != null || tizenFailed != null) {
                            TextButton(onClick = { watchOnPhone() }) {
                                Text(stringResource(R.string.cast_watch_on_phone), color = Color.White)
                            }
                        }
                        if (isCasting) {
                            TextButton(
                                onClick = { watchOnPhone() }
                            ) {
                                Text(
                                    stringResource(R.string.cast_watch_on_phone),
                                    color = Color.White
                                )
                            }
                        }
                        TextButton(onClick = onBack) {
                            Text(stringResource(R.string.back), color = Color.White)
                        }
                    }
                }
            }
        }
    }

    if (sheetOpen) {
        SendToTvSheet(
            dlna = dlna,
            tizen = tizen,
            channelUrl = channel.url,
            onTv = isOnTv,
            activeName = activeTv?.let { tvDisplayName(it) },
            preferDlna = preferDlna,
            onSelect = { entry, protocol ->
                sheetOpen = false
                when (protocol) {
                    TvProtocol.CAST -> {
                        dlna.forget()
                        dlna.stop()
                        tizen.forget()
                        tizen.stop()
                        destination.clear(TvKind.DLNA)
                        destination.clear(TvKind.TIZEN)
                        entry.cast?.let { selectCastRoute(context, it) }
                    }
                    TvProtocol.DLNA -> entry.dlna?.let {
                        tizen.forget()
                        tizen.stop()
                        destination.clear(TvKind.TIZEN)
                        sendToDlna(it)
                    }
                }
            },
            onSelectTizen = { target ->
                sheetOpen = false
                sendToTizen(target)
            },
            onStopSending = {
                sheetOpen = false
                if (isOnTv || activeTv != null) watchOnPhone()
            },
            onDismiss = { sheetOpen = false }
        )
    }
}

/**
 * Mute toggle. The icon says what the player is doing, the description says what
 * tapping it will do.
 */
@Composable
private fun MuteButton(
    muted: Boolean,
    onToggle: () -> Unit,
    modifier: Modifier = Modifier,
    tint: Color = LocalContentColor.current
) {
    IconButton(onClick = onToggle, modifier = modifier) {
        Icon(
            imageVector = if (muted) Icons.Default.VolumeOff else Icons.Default.VolumeUp,
            contentDescription = stringResource(if (muted) R.string.unmute else R.string.mute),
            tint = tint
        )
    }
}

/** Explains silent playback instead of leaving the user guessing. */
@Composable
private fun MutedBadge(modifier: Modifier = Modifier) {
    Row(
        modifier = modifier
            .background(Color.Black.copy(alpha = 0.55f), RoundedCornerShape(50))
            .padding(horizontal = 12.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Icon(
            imageVector = Icons.Default.VolumeOff,
            contentDescription = null,
            tint = Color.White,
            modifier = Modifier.size(16.dp)
        )
        Text(
            text = stringResource(R.string.player_muted),
            color = Color.White,
            style = MaterialTheme.typography.labelMedium
        )
    }
}

private fun Context.findActivity(): Activity? {
    var current: Context = this
    while (current is ContextWrapper) {
        if (current is Activity) return current
        current = current.baseContext
    }
    return null
}

private fun hideSystemBars(activity: Activity) {
    val controller = WindowCompat.getInsetsController(activity.window, activity.window.decorView)
    controller.systemBarsBehavior =
        WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
    controller.hide(WindowInsetsCompat.Type.systemBars())
}

private fun showSystemBars(activity: Activity) {
    WindowCompat.getInsetsController(activity.window, activity.window.decorView)
        .show(WindowInsetsCompat.Type.systemBars())
}
