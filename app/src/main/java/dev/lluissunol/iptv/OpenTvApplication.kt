package dev.lluissunol.iptv

import android.app.Application
import coil.ImageLoader
import coil.ImageLoaderFactory
import dev.lluissunol.iptv.data.ImageHostHealth
import dev.lluissunol.iptv.data.PlaylistRepository
import dev.lluissunol.iptv.data.SettingsStore
import dev.lluissunol.iptv.player.TvDestination
import dev.lluissunol.iptv.player.endCastSession
import dev.lluissunol.iptv.player.dlna.AndroidLanNetworks
import dev.lluissunol.iptv.player.dlna.DlnaClient
import dev.lluissunol.iptv.player.dlna.DlnaSession
import dev.lluissunol.iptv.player.dlna.NoUserAgentProbe
import dev.lluissunol.iptv.player.dlna.SsdpDiscovery
import dev.lluissunol.iptv.player.tizen.TizenClients
import dev.lluissunol.iptv.player.tizen.TizenHttpClient
import dev.lluissunol.iptv.player.tizen.TizenSession
import dev.lluissunol.iptv.player.tizen.TizenSourceSender
import dev.lluissunol.iptv.player.tizen.TizenWsConnector
import okhttp3.Cache
import okhttp3.OkHttpClient
import java.io.File
import java.util.concurrent.TimeUnit

class OpenTvApplication : Application(), ImageLoaderFactory {
    /**
     * Tracks artwork hosts that refuse connections (see [ImageHostHealth]); the
     * playlist screen reads it to explain missing posters.
     */
    val imageHostHealth: ImageHostHealth by lazy { ImageHostHealth() }

    /**
     * Coil's singleton loader with its own OkHttp client: shorter connect
     * timeout than the playlist client (a poster is not worth 20 s) and the
     * unreachable-host short-circuit, so a grid of thousands of posters on a
     * firewalled image server does not open a socket per cell.
     */
    override fun newImageLoader(): ImageLoader = ImageLoader.Builder(this)
        .okHttpClient {
            OkHttpClient.Builder()
                .connectTimeout(10, TimeUnit.SECONDS)
                .readTimeout(20, TimeUnit.SECONDS)
                .followRedirects(true)
                .followSslRedirects(true)
                .addInterceptor(imageHostHealth)
                .build()
        }
        .build()

    /** App-wide DLNA control point; outlives the player screen so Stop is always delivered. */
    internal val dlnaSession: DlnaSession by lazy {
        val lan = AndroidLanNetworks(this)
        DlnaSession(DlnaClient(lan), SsdpDiscovery(this, lan), probe = NoUserAgentProbe())
    }

    /** App-wide session towards the Open IPTV app on a Samsung TV (provisional, unverified). */
    private val tizenClients: TizenClients by lazy { TizenClients(AndroidLanNetworks(this)) }

    internal val tizenSession: TizenSession by lazy {
        TizenSession(TizenHttpClient(tizenClients), TizenWsConnector(tizenClients))
    }

    /** "Send this list to the TV" (Open IPTV app on a Samsung TV, contract section 2b). */
    internal val tizenSourceSender: TizenSourceSender by lazy {
        TizenSourceSender(TizenHttpClient(tizenClients), TizenWsConnector(tizenClients))
    }

    /**
     * The one "where does playback go" state over Cast, DLNA and the Samsung
     * app. Lives here so the list screens and the player share it and rotation
     * never loses it.
     */
    internal val tvDestination: TvDestination by lazy {
        TvDestination(
            stopCast = { endCastSession(this) },
            stopDlna = { dlnaSession.stop(); dlnaSession.forget() },
            stopTizen = { tizenSession.stop(); tizenSession.forget() }
        )
    }

    val settingsStore: SettingsStore by lazy { SettingsStore(this) }

    private val httpClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(20, TimeUnit.SECONDS)
            .readTimeout(60, TimeUnit.SECONDS)
            .followRedirects(true)
            .followSslRedirects(true)
            .cache(Cache(File(cacheDir, "playlist-http"), 20L * 1024 * 1024))
            .build()
    }

    // cacheDir holds the download temp file used when a load has no cache
    // target; it is the app's own cache directory, cleared by the system when
    // storage runs low.
    val playlistRepository: PlaylistRepository by lazy {
        PlaylistRepository(httpClient, cacheDir)
    }
}
