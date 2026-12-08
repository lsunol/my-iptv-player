package dev.lluissunol.iptv.player.dlna

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat
import java.net.SocketException

/**
 * `ACCESS_LOCAL_NETWORK` is enforced on Android 17 (API 37) even at targetSdk 36:
 * without it the SSDP `sendto` fails with EPERM. Older systems do not know it.
 */
internal object LocalNetworkPermission {
    const val NAME = "android.permission.ACCESS_LOCAL_NETWORK"

    /** Pure decision: must the app ask before searching? */
    fun needsRequest(sdkInt: Int, permissionKnown: Boolean, granted: Boolean): Boolean =
        !granted && (sdkInt >= 37 || permissionKnown)

    fun needsRequest(context: Context): Boolean {
        val granted = ContextCompat.checkSelfPermission(context, NAME) == PackageManager.PERMISSION_GRANTED
        if (granted) return false
        val known = runCatching { context.packageManager.getPermissionInfo(NAME, 0) }.isSuccess
        return needsRequest(Build.VERSION.SDK_INT, known, false)
    }

    /** EPERM from the socket layer or a SecurityException: the permission is missing. */
    fun isPermissionFailure(e: Throwable): Boolean {
        var t: Throwable? = e
        var depth = 0
        while (t != null && depth++ < 5) {
            if (t is SecurityException) return true
            if ((t is SocketException || t is java.io.IOException) && t.message?.contains("EPERM") == true) return true
            if (t.javaClass.name == "android.system.ErrnoException" && t.message?.contains("EPERM") == true) return true
            t = t.cause
        }
        return false
    }
}
