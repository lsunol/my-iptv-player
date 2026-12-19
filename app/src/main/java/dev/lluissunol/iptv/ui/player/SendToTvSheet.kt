package dev.lluissunol.iptv.ui.player

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.app.ActivityCompat
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.material3.Button
import dev.lluissunol.iptv.player.dlna.LocalNetworkPermission
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Cast
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.mediarouter.media.MediaRouteSelector
import androidx.mediarouter.media.MediaRouter
import com.google.android.gms.cast.CastDevice
import com.google.android.gms.cast.CastMediaControlIntent
import dev.lluissunol.iptv.R
import dev.lluissunol.iptv.i18n.asString
import dev.lluissunol.iptv.player.CastCandidate
import dev.lluissunol.iptv.player.TvEntry
import dev.lluissunol.iptv.player.TvProtocol
import dev.lluissunol.iptv.player.TvTargets
import dev.lluissunol.iptv.player.dlna.DlnaKind
import dev.lluissunol.iptv.player.dlna.DlnaSearchState
import dev.lluissunol.iptv.player.dlna.DlnaSession
import dev.lluissunol.iptv.player.tizen.TizenSession
import dev.lluissunol.iptv.player.tizen.TizenTarget

/** The single "Send to TV" entry point; opens [SendToTvSheet]. */
@Composable
internal fun SendToTvButton(active: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier) {
    IconButton(onClick = onClick, modifier = modifier) {
        Icon(
            imageVector = Icons.Default.Cast,
            contentDescription = stringResource(R.string.send_to_tv),
            tint = if (active) MaterialTheme.colorScheme.primary else androidx.compose.material3.LocalContentColor.current
        )
    }
}

private fun castSelector(): MediaRouteSelector = MediaRouteSelector.Builder()
    .addControlCategory(
        CastMediaControlIntent.categoryForCast(CastMediaControlIntent.DEFAULT_MEDIA_RECEIVER_APPLICATION_ID)
    )
    .build()

/** Cast routes in range while the picker is open. Empty when Cast cannot run on this device. */
@Composable
private fun rememberCastRoutes(enabled: Boolean): State<List<CastCandidate>> {
    val context = LocalContext.current
    val routes = remember { mutableStateOf<List<CastCandidate>>(emptyList()) }
    DisposableEffect(enabled) {
        if (!enabled) return@DisposableEffect onDispose { }
        val router = runCatching { MediaRouter.getInstance(context.applicationContext) }.getOrNull()
        val selector = runCatching { castSelector() }.getOrNull()
        if (router == null || selector == null) {
            return@DisposableEffect onDispose { }
        }
        fun refresh() {
            routes.value = router.routes
                .filter { it.isEnabled && it.matchesSelector(selector) }
                .map { r ->
                    @Suppress("DEPRECATION")
                    val ip = runCatching { CastDevice.getFromBundle(r.extras)?.inetAddress?.hostAddress }.getOrNull()
                    CastCandidate(r.id, r.name, ip, r)
                }
        }
        val callback = object : MediaRouter.Callback() {
            override fun onRouteAdded(router: MediaRouter, route: MediaRouter.RouteInfo) = refresh()
            override fun onRouteRemoved(router: MediaRouter, route: MediaRouter.RouteInfo) = refresh()
            override fun onRouteChanged(router: MediaRouter, route: MediaRouter.RouteInfo) = refresh()
        }
        runCatching {
            router.addCallback(selector, callback, MediaRouter.CALLBACK_FLAG_REQUEST_DISCOVERY)
            refresh()
        }
        onDispose { runCatching { router.removeCallback(callback) } }
    }
    return routes
}

/** Selects the Cast route of [entry]; the CastPlayer then takes over. */
internal fun selectCastRoute(context: Context, candidate: CastCandidate) {
    val route = candidate.handle as? MediaRouter.RouteInfo ?: return
    runCatching { MediaRouter.getInstance(context.applicationContext).selectRoute(route) }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun SendToTvSheet(
    dlna: DlnaSession,
    tizen: TizenSession,
    /** The channel to be sent, or null when the sheet opens from a list (only picks the TV). */
    channelUrl: String?,
    onTv: Boolean,
    /** Name of the TV in use, shown in the header with the "Watch on phone" button. */
    activeName: String? = null,
    preferDlna: Boolean,
    onSelect: (TvEntry, TvProtocol) -> Unit,
    onSelectTizen: (TizenTarget) -> Unit,
    onStopSending: () -> Unit,
    onDismiss: () -> Unit,
    /** Only Samsung TVs with the Open IPTV app (sending a list, contract section 2b). */
    appOnly: Boolean = false
) {
    val browse = channelUrl == null
    val kind = remember(channelUrl) { channelUrl?.let { dev.lluissunol.iptv.player.dlna.DlnaMedia.classify(it) } }
    val search by dlna.search.collectAsState()
    val context = LocalContext.current

    // Android 17 enforces ACCESS_LOCAL_NETWORK: ask (after a short explanation) before searching.
    var permission by remember {
        mutableIntStateOf(if (LocalNetworkPermission.needsRequest(context)) PERM_EXPLAIN else PERM_OK)
    }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        permission = when {
            granted -> PERM_OK
            context.findActivity()?.let {
                ActivityCompat.shouldShowRequestPermissionRationale(it, LocalNetworkPermission.NAME)
            } == true -> PERM_DENIED
            else -> PERM_BLOCKED
        }
    }
    // Cast discovery runs in Google Play Services and needs no local-network permission.
    val castRoutes by rememberCastRoutes(enabled = true)

    // The user may grant it in Settings and come back.
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        if (permission != PERM_OK && !LocalNetworkPermission.needsRequest(context)) permission = PERM_OK
    }

    LaunchedEffect(permission) { if (permission == PERM_OK) dlna.startSearch() }
    DisposableEffect(Unit) {
        onDispose {
            dlna.stopSearch()
            tizen.clearTargets()
        }
    }

    // Stale results never show next to the permission message.
    val dlnaDevices = if (permission == PERM_OK) (search as? DlnaSearchState.Done)?.devices.orEmpty() else emptyList()
    val entries = remember(castRoutes, dlnaDevices) { TvTargets.merge(castRoutes, dlnaDevices) }
    val tizenDetected by tizen.targets.collectAsState()
    val tizenTargets = if (permission == PERM_OK) tizenDetected else emptyList()
    // The TV app is probed for every renderer that may be a Samsung, whatever the format.
    LaunchedEffect(dlnaDevices) { tizen.detect(dlnaDevices) }
    val searching = search is DlnaSearchState.Searching
    val error = (search as? DlnaSearchState.Done)?.error
    val permissionFailure = permission == PERM_OK && (search as? DlnaSearchState.Done)?.permissionDenied == true
    val blocked = permission == PERM_BLOCKED || permission == PERM_DENIED || permissionFailure

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ) {
        Column(Modifier.padding(horizontal = 16.dp).padding(bottom = 24.dp)) {
            Text(
                if (appOnly) {
                    stringResource(R.string.tizen_source_title)
                } else if (onTv && activeName != null) {
                    stringResource(R.string.tv_sending_to, activeName)
                } else {
                    stringResource(R.string.send_to_tv)
                },
                style = MaterialTheme.typography.titleLarge
            )
            Spacer(Modifier.height(12.dp))

            if (onTv) {
                OutlinedButton(onClick = onStopSending, modifier = Modifier.fillMaxWidth()) {
                    Text(
                        stringResource(
                            if (activeName != null) R.string.cast_watch_on_phone else R.string.send_to_tv_stop
                        )
                    )
                }
                Spacer(Modifier.height(8.dp))
                Text(
                    stringResource(R.string.send_to_tv_change),
                    style = MaterialTheme.typography.titleSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            } else if (browse && permission == PERM_OK) {
                Text(
                    stringResource(if (appOnly) R.string.tizen_source_hint else R.string.send_to_tv_browse_hint),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Spacer(Modifier.height(8.dp))
            }

            if (permission == PERM_EXPLAIN) {
                Text(stringResource(R.string.local_network_rationale), style = MaterialTheme.typography.bodyMedium)
                Spacer(Modifier.height(8.dp))
                Button(onClick = { launcher.launch(LocalNetworkPermission.NAME) }, modifier = Modifier.fillMaxWidth()) {
                    Text(stringResource(R.string.local_network_continue))
                }
            } else if (blocked) {
                Text(
                    stringResource(R.string.dlna_error_permission),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.error
                )
                Spacer(Modifier.height(8.dp))
                // Also when blocked: the dialog may have been closed without choosing.
                run {
                    OutlinedButton(onClick = { launcher.launch(LocalNetworkPermission.NAME) }, modifier = Modifier.fillMaxWidth()) {
                        Text(stringResource(R.string.local_network_continue))
                    }
                }
                Button(onClick = { openAppSettings(context) }, modifier = Modifier.fillMaxWidth()) {
                    Text(stringResource(R.string.local_network_open_settings))
                }
            }

            if (searching) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    Text(stringResource(R.string.send_to_tv_searching), style = MaterialTheme.typography.bodyMedium)
                }
                Spacer(Modifier.height(8.dp))
            }

            LazyColumn(Modifier.heightIn(max = 360.dp)) {
                if (!appOnly) {
                    items(entries, key = { it.key }) { entry ->
                        TvRow(entry, kind, preferDlna, browse, onSelect)
                    }
                }
                items(tizenTargets, key = { "tizen:" + it.ip }) { target ->
                    TizenRow(target, onSelectTizen)
                }
            }

            if (permission == PERM_OK && !permissionFailure && !searching && (appOnly || entries.isEmpty()) && tizenTargets.isEmpty()) {
                Text(
                    text = (error?.asString()) ?: stringResource(if (appOnly) R.string.tizen_source_none else R.string.send_to_tv_none),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            if (permission == PERM_OK && !permissionFailure && !searching) {
                TextButton(onClick = { dlna.startSearch() }) {
                    Text(stringResource(R.string.send_to_tv_search_again))
                }
            }
        }
    }
}

private const val PERM_OK = 0
private const val PERM_EXPLAIN = 1
private const val PERM_DENIED = 2
private const val PERM_BLOCKED = 3

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}

private fun openAppSettings(context: Context) {
    val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    runCatching { context.startActivity(intent) }
}

@Composable
private fun TvRow(
    entry: TvEntry,
    kind: DlnaKind?,
    preferDlna: Boolean,
    browse: Boolean,
    onSelect: (TvEntry, TvProtocol) -> Unit
) {
    val protocol = if (browse) TvTargets.protocolForBrowse(entry) else TvTargets.protocolFor(entry, kind, preferDlna)
    val enabled = protocol != null
    val title = if (entry.grouped) {
        entry.name
    } else {
        stringResource(
            R.string.tv_entry_label,
            entry.name,
            stringResource(if (entry.cast != null) R.string.tv_protocol_cast else R.string.tv_protocol_dlna)
        )
    }
    val subtitle = when {
        !enabled -> stringResource(R.string.send_to_tv_unsupported)
        entry.grouped -> stringResource(R.string.tv_both_protocols)
        else -> listOfNotNull(entry.dlna?.manufacturer, entry.dlna?.model).joinToString(" ")
    }
    Column(
        Modifier
            .fillMaxWidth()
            .clickable(enabled = enabled, role = Role.Button) { onSelect(entry, protocol!!) }
            .padding(vertical = 12.dp)
    ) {
        Text(
            title,
            style = MaterialTheme.typography.bodyLarge,
            color = if (enabled) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurface.copy(alpha = 0.5f)
        )
        if (subtitle.isNotEmpty()) {
            Text(
                subtitle,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
}

@Composable
private fun TizenRow(target: TizenTarget, onSelect: (TizenTarget) -> Unit) {
    Column(
        Modifier
            .fillMaxWidth()
            .clickable(role = Role.Button) { onSelect(target) }
            .padding(vertical = 12.dp)
    ) {
        Text(
            stringResource(R.string.tizen_entry_label, target.name),
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurface
        )
        Text(
            stringResource(R.string.tizen_row_subtitle),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
    }
}
