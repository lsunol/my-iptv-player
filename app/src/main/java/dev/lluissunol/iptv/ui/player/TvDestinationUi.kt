package dev.lluissunol.iptv.ui.player

import android.content.Context
import android.widget.Toast
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Tv
import androidx.compose.material.icons.outlined.Tv
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.lluissunol.iptv.OpenTvApplication
import dev.lluissunol.iptv.R
import dev.lluissunol.iptv.player.ActiveTvTarget
import dev.lluissunol.iptv.player.TvDestination
import dev.lluissunol.iptv.player.TvKind
import dev.lluissunol.iptv.player.TvProtocol
import dev.lluissunol.iptv.player.endCastSession

/** Name to show for [target]: the TV's own name, or a generic word if it gave none. */
@Composable
internal fun tvDisplayName(target: ActiveTvTarget): String =
    target.name.ifBlank { stringResource(R.string.tv_unnamed) }

/**
 * "Watch on phone": the one action that stops whatever TV session is active and
 * forgets the TV. The TV app has no stop event, so for it the user is told to
 * press Back on the TV remote. Returns the target that was active.
 */
internal fun stopSendingToTv(context: Context, destination: TvDestination): ActiveTvTarget? {
    val previous = destination.stopAndForget()
    if (previous?.kind == TvKind.TIZEN) {
        Toast.makeText(context, R.string.tizen_release_hint, Toast.LENGTH_LONG).show()
    }
    return previous
}

/** The list screens' TV button: outline when sending to the phone, filled and branded on a TV. */
@Composable
internal fun TvDestinationButton(active: ActiveTvTarget?, onClick: () -> Unit, modifier: Modifier = Modifier) {
    IconButton(onClick = onClick, modifier = modifier) {
        if (active == null) {
            Icon(
                imageVector = Icons.Outlined.Tv,
                contentDescription = stringResource(R.string.send_to_tv),
                tint = MaterialTheme.colorScheme.onSurfaceVariant
            )
        } else {
            Icon(
                imageVector = Icons.Filled.Tv,
                contentDescription = stringResource(R.string.send_to_tv_active_cd, tvDisplayName(active)),
                tint = MaterialTheme.colorScheme.primary
            )
        }
    }
}

/** One-line "Sending to <TV> · Watch on phone" strip under the top bar. Closing it stops nothing. */
@Composable
internal fun TvDestinationStrip(
    target: ActiveTvTarget,
    onWatchOnPhone: () -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier
) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        color = MaterialTheme.colorScheme.secondaryContainer,
        contentColor = MaterialTheme.colorScheme.onSecondaryContainer,
        shape = RoundedCornerShape(0.dp)
    ) {
        Row(
            modifier = Modifier.heightIn(min = 40.dp).padding(start = 16.dp, end = 4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = stringResource(R.string.tv_sending_to, tvDisplayName(target)),
                style = MaterialTheme.typography.labelLarge,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            TextButton(onClick = onWatchOnPhone) {
                Text(stringResource(R.string.cast_watch_on_phone), style = MaterialTheme.typography.labelLarge)
            }
            IconButton(onClick = onClose, modifier = Modifier.size(40.dp)) {
                Icon(
                    imageVector = Icons.Filled.Close,
                    contentDescription = stringResource(R.string.tv_strip_close),
                    modifier = Modifier.size(18.dp),
                    tint = LocalContentColor.current
                )
            }
        }
    }
}

/**
 * The "Send to TV" sheet as opened from a list screen, before any channel: it
 * only picks (and remembers) the TV, nothing is sent. The next channel opened
 * goes to it. With a TV already active it offers "Watch on phone" and the list
 * to change TV.
 */
@Composable
internal fun TvDestinationSheet(active: ActiveTvTarget?, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val app = context.applicationContext as OpenTvApplication
    val destination = app.tvDestination
    val dlna = app.dlnaSession
    val tizen = app.tizenSession

    SendToTvSheet(
        dlna = dlna,
        tizen = tizen,
        channelUrl = null,
        onTv = active != null,
        activeName = active?.let { tvDisplayName(it) },
        preferDlna = false,
        onSelect = { entry, protocol ->
            onDismiss()
            when (protocol) {
                TvProtocol.CAST -> {
                    // The session listener makes the TV the destination once it connects.
                    dlna.stop(); dlna.forget(); tizen.stop(); tizen.forget()
                    destination.clear(TvKind.DLNA)
                    destination.clear(TvKind.TIZEN)
                    entry.cast?.let { selectCastRoute(context, it) }
                }
                TvProtocol.DLNA -> entry.dlna?.let {
                    endCastSession(context)
                    destination.clear(TvKind.CAST)
                    tizen.stop(); tizen.forget()
                    dlna.remember(it)
                    destination.activate(TvKind.DLNA, it.name)
                }
            }
        },
        onSelectTizen = { target ->
            onDismiss()
            endCastSession(context)
            destination.clear(TvKind.CAST)
            dlna.stop(); dlna.forget()
            tizen.remember(target)
            destination.activate(TvKind.TIZEN, target.name)
        },
        onStopSending = {
            onDismiss()
            stopSendingToTv(context, destination)
        },
        onDismiss = onDismiss
    )
}
