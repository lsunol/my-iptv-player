package dev.lluissunol.iptv.player.dlna

import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.IOException
import java.util.concurrent.TimeUnit

/** Asks the provider what it would answer to a client that sends no User-Agent. */
internal fun interface StreamProbe {
    /** HTTP status of the final response, or null when it could not be determined. Never throws. */
    suspend fun status(url: String): Int?
}

/** Whether the provider refuses unidentified clients (what some TVs are). */
internal fun isProviderBlock(status: Int?): Boolean = status == 403

/**
 * HEAD (GET if the server dislikes HEAD) without a User-Agent, short timeouts, at
 * most one redirect followed. The URL is never logged.
 */
internal class NoUserAgentProbe(
    private val client: OkHttpClient = defaultClient()
) : StreamProbe {
    override suspend fun status(url: String): Int? = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
        try {
            var target = url
            var code: Int? = null
            for (hop in 0..1) {
                val first = request(target, head = true)
                var (c, location) = first
                if (c == 405 || c == 501) {
                    val retry = request(target, head = false)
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
            DlnaLog.warn("probe", e)
            null
        } catch (e: Exception) {
            DlnaLog.warn("probe", e)
            null
        }
    }

    private fun request(url: String, head: Boolean): Pair<Int, String?> {
        val base = Request.Builder().url(url)
        val request = if (head) base.head().build() else base.get().build()
        client.newCall(request).execute().use { r ->
            val location = r.header("Location")?.let { r.request.url.resolve(it)?.toString() }
            return r.code to location
        }
    }

    companion object {
        fun defaultClient(): OkHttpClient = OkHttpClient.Builder()
            .connectTimeout(4, TimeUnit.SECONDS)
            .readTimeout(4, TimeUnit.SECONDS)
            .callTimeout(6, TimeUnit.SECONDS)
            .followRedirects(false)
            .followSslRedirects(false)
            // Network interceptors run after OkHttp adds its default User-Agent.
            .addNetworkInterceptor { chain ->
                chain.proceed(chain.request().newBuilder().removeHeader("User-Agent").build())
            }
            .build()
    }
}
