package dev.lluissunol.iptv.player.dlna

import android.util.Log

/**
 * Diagnostics for the DLNA layer. Logs the phase, the exception class and a
 * sanitised message. Never a stream URL: any URL inside a message is replaced
 * (the TV's IP and port are passed explicitly in [where]).
 */
internal object DlnaLog {
    private const val TAG = "OpenIptvDlna"
    private val URL = Regex("""https?://\S+""", RegexOption.IGNORE_CASE)

    // Messages such as `Unable to resolve host "x"` or `Failed to connect to x/1.2.3.4:8080`.
    private val QUOTED_HOST = Regex("""host\s+"[^"]*"""", RegexOption.IGNORE_CASE)
    private val HOST_PORT = Regex("""[^\s"'/]*/\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?|[\w.-]+:\d{2,5}""")

    fun sanitize(message: String): String = message
        .let { URL.replace(it, "<url>") }
        .let { QUOTED_HOST.replace(it, "host <host>") }
        .let { HOST_PORT.replace(it, "<host>") }

    fun describe(e: Throwable): String {
        val msg = e.message?.let { sanitize(it).take(200) }
        return if (msg.isNullOrBlank()) e.javaClass.name else "${e.javaClass.name}: $msg"
    }

    fun warn(phase: String, e: Throwable, where: String? = null) {
        val line = buildString {
            append(phase)
            if (where != null) append(" [").append(where).append(']')
            append(": ").append(describe(e))
        }
        // android.util.Log is not available in plain JVM unit tests.
        runCatching { Log.w(TAG, line) }
    }

    fun info(message: String) {
        runCatching { Log.i(TAG, message) }
    }
}
