package sub.thewyj.uk.meridian

import android.content.Context
import android.util.Log
import com.follow.clash.core.Core
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong
import org.json.JSONObject

/**
 * Process-global owner for the native Mihomo core library, event listener
 * generation token, bounded I/O thread pool, and Keystore synchronization.
 *
 * Lives independently of [MainActivity] so Activity recreation while
 * [MeridianVpnService] is running never loses `coreLoaded` state or clobbers
 * the active core event listener.
 */
object CoreRuntime {
    private const val TAG = "MeridianVpn"

    @Volatile
    var coreLoaded: Boolean = false
        private set

    val activeListenerGen = AtomicLong(0L)
    val keystoreLock = Any()

    val ioPool: ExecutorService = Executors.newFixedThreadPool(4) { r ->
        Thread(r, "MeridianCoreIO").apply { isDaemon = true }
    }

    @Synchronized
    fun ensureLoaded(context: Context) {
        if (!coreLoaded) {
            Core.load()
            coreLoaded = true
            AndroidNetworkObserver.start(context.applicationContext)
        }
    }

    fun safeForceGC(reason: String) {
        if (!coreLoaded) return
        try {
            Core.forceGC()
            Log.i(TAG, "Core.forceGC triggered reason=$reason")
        } catch (t: Throwable) {
            Log.w(TAG, "Core.forceGC failed: ${t.javaClass.simpleName}")
        }
    }

    /**
     * Ensures `initParams.version` is populated with the real Android SDK level
     * whenever missing or `<= 0` so Go core uses ConnectivityManager UID lookup
     * on Android 10+ (API 29+) instead of SELinux-blocked `/proc/net/tcp`.
     */
    fun ensureSdkVersionInInitJson(initJson: String, sdkInt: Int): String {
        return try {
            val obj = if (initJson.isBlank()) JSONObject() else JSONObject(initJson)
            if (obj.optInt("version", 0) <= 0) {
                obj.put("version", sdkInt)
            }
            obj.toString()
        } catch (_: Throwable) {
            initJson
        }
    }
}
