package dev.lluissunol.iptv.player.dlna

import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.IOException
import java.util.concurrent.TimeUnit

/** Asks the provider what it would answer to a client with or without a User-Agent. */
internal fun interface StreamProbe {
    /**
     * HTTP status of the final response, or null when it could not be determined.
     * [identified] false sends no User-Agent (as TVs do), true sends the app's own. Never throws.
     */
    suspend fun status(url: String, identified: Boolean): Int?
}

/** The provider let the app's own User-Agent through. */
internal fun isIdentifiedOk(status: Int?): Boolean = status != null && status in 200..399

/** A 403 for an unidentified client; it only means "blocked" if an identified one gets through. */
internal fun isProviderBlock(status: Int?): Boolean = status == 403

/**
 * HEAD (GET if the server dislikes HEAD) without a User-Agent, short timeouts, at
 * most one redirect followed. The URL is never logged.
 */
internal class NoUserAgentProbe(
    private val client: OkHttpClient = defaultClient()
) : StreamProbe {
    override suspend fun status(url: String, identified: Boolean): Int? = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
        try {
            var target = url
            var code: Int? = null
            for (hop in 0..1) {
                val first = request(target, head = true, identified)
                var (c, location) = first
                if (c == 405 || c == 501) {
                    val retry = request(target, head = false, identified)
                    c = retry.first
                    location = retry.second
                }
                code = c
                if (c in 300..399 && location != null && hop == 0) {
                    target = location
                    continue
                }
                break
            }
            code
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: IOException) {
            DlnaLog.info("probe: ${e.javaClass.simpleName}")
            null
        } catch (e: Exception) {
            DlnaLog.info("probe: ${e.javaClass.simpleName}")
            null
        }
    }

    private fun request(url: String, head: Boolean, identified: Boolean): Pair<Int, String?> {
        val base = Request.Builder().url(url)
        if (identified) base.header(IDENTIFIED_HEADER, "1")
        val request = if (head) base.head().build() else base.get().build()
        client.newCall(request).execute().use { r ->
            val location = r.header("Location")?.let { r.request.url.resolve(it)?.toString() }
            return r.code to location
        }
    }

    companion object {
        /** Internal marker (never sent): keeps OkHttp's default User-Agent for this request. */
        private const val IDENTIFIED_HEADER = "X-Open-Iptv-Identified"

        fun defaultClient(): OkHttpClient = OkHttpClient.Builder()
            .connectTimeout(4, TimeUnit.SECONDS)
            .readTimeout(4, TimeUnit.SECONDS)
            .callTimeout(6, TimeUnit.SECONDS)
            .followRedirects(false)
            .followSslRedirects(false)
            // Network interceptors run after OkHttp adds its default User-Agent.
            .addNetworkInterceptor { chain ->
                val req = chain.request()
                val b = req.newBuilder().removeHeader(IDENTIFIED_HEADER)
                if (req.header(IDENTIFIED_HEADER) == null) b.removeHeader("User-Agent")
                chain.proceed(b.build())
            }
            .build()
    }
}
