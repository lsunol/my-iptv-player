package dev.lluissunol.iptv.player.dlna

import android.net.Network
import dev.lluissunol.iptv.R
import dev.lluissunol.iptv.i18n.UiText
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

internal data class HttpReply(val code: Int, val body: String)

internal interface DlnaTransport {
    suspend fun fetch(url: String): String
    suspend fun post(url: String, soapAction: String, body: String): HttpReply
}

/**
 * OkHttp for the local network only. No redirects (a SOAP body carrying the
 * stream URL is never replayed elsewhere), no cache, and every request is
 * refused unless the host is a private/link-local IPv4 literal.
 */
internal class DlnaClient(private val lan: LanNetworkSource? = null) : DlnaTransport {
    private val base = OkHttpClient.Builder()
        .connectTimeout(3, TimeUnit.SECONDS)
        .readTimeout(5, TimeUnit.SECONDS)
        .writeTimeout(5, TimeUnit.SECONDS)
        .followRedirects(false)
        .followSslRedirects(false)
        .build()

    private var bound: Pair<Network, OkHttpClient>? = null

    /**
     * Every request goes out through the Wi-Fi/Ethernet network (same as the SSDP
     * socket), never the default one, which may be a VPN or mobile data. The bound
     * client is rebuilt only when the network changes.
     */
    @Synchronized
    private fun clientFor(url: String): OkHttpClient {
        val source = lan ?: return base
        val network = source.networkFor(DeviceDescription.hostOf(url))
            ?: throw DlnaException(UiText.of(R.string.dlna_error_no_wifi))
        bound?.let { if (it.first == network) return it.second }
        val client = base.newBuilder().socketFactory(network.socketFactory).build()
        bound = network to client
        return client
    }

    override suspend fun fetch(url: String): String {
        val reply = execute(Request.Builder().url(guard(url)).get().build())
        if (reply.code !in 200..299) throw IOException("HTTP ${reply.code}")
        return reply.body
    }

    override suspend fun post(url: String, soapAction: String, body: String): HttpReply {
        val request = Request.Builder()
            .url(guard(url))
            .header("SOAPACTION", soapAction)
            .post(body.toRequestBody("text/xml; charset=\"utf-8\"".toMediaType()))
            .build()
        return execute(request)
    }

    private fun guard(url: String): String {
        if (!LocalNetwork.isLocalIpv4(DeviceDescription.hostOf(url))) throw IOException("Not a local address")
        return url
    }

    private suspend fun execute(request: Request): HttpReply {
        val response = clientFor(request.url.toString()).newCall(request).await()
        response.use {
            val source = it.body?.source() ?: return HttpReply(it.code, "")
            source.request(SafeXml.MAX_CHARS.toLong())
            val size = minOf(source.buffer.size, SafeXml.MAX_CHARS.toLong())
            return HttpReply(it.code, source.buffer.readUtf8(size))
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
}
