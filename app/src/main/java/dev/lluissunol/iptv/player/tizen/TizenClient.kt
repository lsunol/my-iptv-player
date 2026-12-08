package dev.lluissunol.iptv.player.tizen

import android.annotation.SuppressLint
import android.net.Network
import dev.lluissunol.iptv.R
import dev.lluissunol.iptv.i18n.UiText
import dev.lluissunol.iptv.player.dlna.DeviceDescription
import dev.lluissunol.iptv.player.dlna.DlnaException
import dev.lluissunol.iptv.player.dlna.DlnaLog
import dev.lluissunol.iptv.player.dlna.HttpReply
import dev.lluissunol.iptv.player.dlna.LanNetworkSource
import dev.lluissunol.iptv.player.dlna.LocalNetwork
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Call
import okhttp3.Callback
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.io.IOException
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLContext
import javax.net.ssl.X509TrustManager
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * OkHttp clients for the TV app, bound to the Wi-Fi/Ethernet network like the DLNA
 * ones. Every request is refused unless the host is a private/link-local IPv4
 * literal; redirects are never followed.
 */
internal class TizenClients(private val lan: LanNetworkSource?) {
    private val base = OkHttpClient.Builder()
        .connectTimeout(3, TimeUnit.SECONDS)
        .readTimeout(4, TimeUnit.SECONDS)
        .writeTimeout(4, TimeUnit.SECONDS)
        .followRedirects(false)
        .followSslRedirects(false)
        .build()

    private val cache = HashMap<Pair<Triple<Boolean, Boolean, Boolean>, Network?>, OkHttpClient>()

    /** [socket] keeps a WebSocket open (no read timeout, ping to hold the NAT). */
    @Synchronized
    fun client(ip: String, trustAll: Boolean = false, socket: Boolean = false, slow: Boolean = false): OkHttpClient {
        if (!LocalNetwork.isLocalIpv4(ip)) throw IOException("Not a local address")
        val network = if (lan == null) null else lan.networkFor(ip)
            ?: throw DlnaException(UiText.of(R.string.dlna_error_no_wifi))
        return cache.getOrPut(Triple(trustAll, socket, slow) to network) { build(network, trustAll, socket, slow) }
    }

    private fun build(network: Network?, trustAll: Boolean, socket: Boolean, slow: Boolean): OkHttpClient {
        var b = base.newBuilder()
        // The launch POST answers after ~5-6 s on a real TV.
        if (slow) b = b.readTimeout(15, TimeUnit.SECONDS)
        if (network != null) b = b.socketFactory(network.socketFactory)
        if (socket) b = b.readTimeout(0, TimeUnit.MILLISECONDS).pingInterval(15, TimeUnit.SECONDS)
        if (trustAll) b = trustAllForPrivateHost(b)
        return b.build()
    }

    /**
     * The TV's wss certificate is self-signed, so it cannot be validated. This
     * relaxed client is built only here, used only by [TizenWsConnector] for the
     * wss attempt, and [client] has already checked the host is a private IPv4
     * literal. No other connection in the app uses it.
     */
    @SuppressLint("CustomX509TrustManager", "TrustAllX509TrustManager")
    private fun trustAllForPrivateHost(b: OkHttpClient.Builder): OkHttpClient.Builder {
        val tm = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) = Unit
            override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) = Unit
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        val ctx = SSLContext.getInstance("TLS").apply { init(null, arrayOf(tm), SecureRandom()) }
        return b.sslSocketFactory(ctx.socketFactory, tm).hostnameVerifier { _, _ -> true }
    }
}

internal class TizenHttpClient(private val clients: TizenClients) : TizenHttp {
    override suspend fun get(url: String): HttpReply =
        execute(url, Request.Builder().url(url).get().build(), slow = false)

    override suspend fun post(url: String, json: String): HttpReply =
        execute(url, Request.Builder().url(url).post(json.toRequestBody("application/json".toMediaType())).build(), slow = true)

    private suspend fun execute(url: String, request: Request, slow: Boolean): HttpReply {
        val ip = DeviceDescription.hostOf(url) ?: throw IOException("Bad address")
        val response = clients.client(ip, slow = slow).newCall(request).await()
        response.use {
            val source = it.body?.source() ?: return HttpReply(it.code, "")
            source.request(MAX_BODY)
            return HttpReply(it.code, source.buffer.readUtf8(minOf(source.buffer.size, MAX_BODY)))
        }
    }

    private suspend fun Call.await(): Response = suspendCancellableCoroutine { cont ->
        cont.invokeOnCancellation { cancel() }
        enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) {
                if (cont.isActive) cont.resumeWithException(e)
            }

            override fun onResponse(call: Call, response: Response) {
                cont.resume(response) { _ -> response.close() }
            }
        })
    }

    private companion object {
        const val MAX_BODY = 64L * 1024
    }
}

internal class TizenWsConnector(private val clients: TizenClients) : TizenConnector {
    override suspend fun open(ip: String, secure: Boolean): TizenChannel? {
        val client = try {
            clients.client(ip, trustAll = secure, socket = true)
        } catch (e: IOException) {
            return null
        } catch (e: DlnaException) {
            return null
        }
        val channel = WsChannel()
        val opened = CompletableDeferred<Boolean>()
        val request = Request.Builder().url(TizenProtocol.channelUrl(ip, secure)).build()
        val ws = client.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                opened.complete(true)
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                if (text.length <= MAX_MESSAGE) channel.queue.trySend(text)
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                webSocket.close(1000, null)
                channel.queue.close()
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                channel.queue.close()
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                DlnaLog.info("tizen ws failure: ${t.javaClass.simpleName}")
                opened.complete(false)
                channel.queue.close()
            }
        })
        channel.ws = ws
        val ok = try {
            withTimeoutOrNull(OPEN_TIMEOUT_MS) { opened.await() } == true
        } catch (e: Exception) {
            ws.cancel()
            throw e
        }
        if (!ok) {
            ws.cancel()
            channel.queue.close()
            return null
        }
        return channel
    }

    private class WsChannel : TizenChannel {
        val queue = Channel<String>(Channel.UNLIMITED)
        lateinit var ws: WebSocket
        override val incoming: ReceiveChannel<String> get() = queue
        override fun send(text: String): Boolean = ws.send(text)
        override fun close() {
            runCatching { ws.close(1000, null) }
            queue.close()
        }
    }

    private companion object {
        const val OPEN_TIMEOUT_MS = 4_000L
        const val MAX_MESSAGE = 16 * 1024
    }
}
