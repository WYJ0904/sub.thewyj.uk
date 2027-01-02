package sub.thewyj.uk.meridian

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.ProxyInfo
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.PowerManager
import android.service.quicksettings.TileService
import android.util.Log
import android.util.LruCache
import com.follow.clash.core.Core
import java.io.File
import java.net.InetSocketAddress
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import org.json.JSONObject

/**
 * Real Android native VpnService backed by locked `libclash.so`
 * (`FlClash v0.9.5` / `Mihomo v1.19.34`).
 *
 * Lifecycle invariants:
 * - All TUN start/stop operations execute serially on [worker].
 * - [pfd] remains owned by [vpnInterface] until immediately before
 *   [Core.startTun]; once [Core.startTun] is entered, Go unconditionally owns
 *   and closes the detached FD on every return path (including errors).
 * - Stale failed starts never overwrite or terminate a newer generation.
 */
class MeridianVpnService : VpnService() {
    companion object {
        const val ACTION_START = "sub.thewyj.uk.meridian.VPN_START"
        const val ACTION_STOP = "sub.thewyj.uk.meridian.VPN_STOP"
        const val EXTRA_OPTIONS_JSON = "options_json"

        private const val TAG = "MeridianVpn"
        private const val CHANNEL_ID = "meridian_vpn_status"
        private const val NOTIFICATION_ID = 10010
        private const val IPV4_ADDR = "172.19.0.1"
        private const val IPV4_PREFIX = 30
        private const val IPV4_DNS = "172.19.0.2"
        private const val IPV6_ADDR = "fdfe:dcba:9876::1"
        private const val IPV6_PREFIX = 126
        private const val IPV6_DNS = "fdfe:dcba:9876::2"
        private const val PREFS_VPN = "meridian_vpn_state"
        private const val PREFS_UI = "meridian_ui_prefs"
        private const val KEY_LAST_OPTIONS = "last_options_json"
        private const val KEY_SPEED_NOTIFICATION = "speed_notification"
        private const val UID_CACHE_MAX_SIZE = 256
        private const val COLD_BOOTSTRAP_TIMEOUT_SEC = 15L

        @Volatile
        var activeInstance: MeridianVpnService? = null
            private set

        /**
         * Safely stops the active VPN service even when bound by Android
         * Always-On VPN (`stopService()` alone is a no-op while bound).
         */
        fun requestStop(context: Context) {
            val appCtx = context.applicationContext
            val active = activeInstance
            if (active != null) {
                val stopGen = startGeneration.incrementAndGet()
                val posted = active.executeOnWorker {
                    active.stopVpnOnWorker(
                        expectedGen = stopGen,
                        nextState = VpnRunState.STOPPED,
                        error = "",
                        stopStartId = null,
                        stopServiceWhenDone = true,
                    )
                }
                if (posted) return
            }
            try {
                appCtx.stopService(Intent(appCtx, MeridianVpnService::class.java))
            } catch (_: Throwable) {
            }
            if (active == null && VpnRuntimeState.runState != VpnRunState.STOPPED) {
                VpnRuntimeState.update(VpnRunState.STOPPED)
                requestTileRefresh(appCtx)
            }
        }

        // Process-global generation counter so a dying old service instance's
        // worker cannot tear down a newly restarted instance's live TUN.
        private val startGeneration = AtomicInteger(0)

        fun refreshSpeedNotification(enabled: Boolean) {
            activeInstance?.applySpeedNotificationPreference(enabled)
        }

        internal fun requestTileRefresh(context: Context) {
            try {
                TileService.requestListeningState(
                    context.applicationContext,
                    ComponentName(context.applicationContext, MeridianTileService::class.java),
                )
            } catch (_: Throwable) {
            }
        }

        private val HTTP_PROXY_LOCAL_BYPASS = listOf(
            "localhost",
            "*.local",
            "127.*",
            "10.*",
            "172.16.*",
            "172.17.*",
            "172.18.*",
            "172.19.*",
            "172.20.*",
            "172.21.*",
            "172.22.*",
            "172.23.*",
            "172.24.*",
            "172.25.*",
            "172.26.*",
            "172.27.*",
            "172.28.*",
            "172.29.*",
            "172.30.*",
            "172.31.*",
            "192.168.*",
            "::1",
            "fc00::*",
            "fd*",
            "fe80::*",
        )

        // API 24+ complement of [::/16, fc00::/7, fe80::/10, ff00::/8]:
        // excludes loopback (::1/128), ULA, link-local, and multicast while
        // keeping NAT64 (64:ff9b::/96) and all global unicast (2000::/3).
        private val PUBLIC_IPV6_ROUTES = listOf(
            "1::" to 16,
            "2::" to 15,
            "4::" to 14,
            "8::" to 13,
            "10::" to 12,
            "20::" to 11,
            "40::" to 10,
            "80::" to 9,
            "100::" to 8,
            "200::" to 7,
            "400::" to 6,
            "800::" to 5,
            "1000::" to 4,
            "2000::" to 3,
            "4000::" to 2,
            "8000::" to 2,
            "c000::" to 3,
            "e000::" to 4,
            "f000::" to 5,
            "f800::" to 6,
            "fe00::" to 9,
            "fec0::" to 10,
        )

        // API 24-32 exact complement of RFC1918, CGNAT (100.64/10), loopback (127/8),
        // link-local (169.254/16), multicast (224/4), and reserved/broadcast (240/4).
        private val PUBLIC_IPV4_ROUTES = listOf(
            "0.0.0.0" to 5,
            "8.0.0.0" to 7,
            "11.0.0.0" to 8,
            "12.0.0.0" to 6,
            "16.0.0.0" to 4,
            "32.0.0.0" to 3,
            "64.0.0.0" to 3,
            "96.0.0.0" to 6,
            "100.0.0.0" to 10,
            "100.128.0.0" to 9,
            "101.0.0.0" to 8,
            "102.0.0.0" to 7,
            "104.0.0.0" to 5,
            "112.0.0.0" to 5,
            "120.0.0.0" to 6,
            "124.0.0.0" to 7,
            "126.0.0.0" to 8,
            "128.0.0.0" to 3,
            "160.0.0.0" to 5,
            "168.0.0.0" to 8,
            "169.0.0.0" to 9,
            "169.128.0.0" to 10,
            "169.192.0.0" to 11,
            "169.224.0.0" to 12,
            "169.240.0.0" to 13,
            "169.248.0.0" to 14,
            "169.252.0.0" to 15,
            "169.255.0.0" to 16,
            "170.0.0.0" to 7,
            "172.0.0.0" to 12,
            "172.32.0.0" to 11,
            "172.64.0.0" to 10,
            "172.128.0.0" to 9,
            "173.0.0.0" to 8,
            "174.0.0.0" to 7,
            "176.0.0.0" to 4,
            "192.0.0.0" to 9,
            "192.128.0.0" to 11,
            "192.160.0.0" to 13,
            "192.169.0.0" to 16,
            "192.170.0.0" to 15,
            "192.172.0.0" to 14,
            "192.176.0.0" to 12,
            "192.192.0.0" to 10,
            "193.0.0.0" to 8,
            "194.0.0.0" to 7,
            "196.0.0.0" to 6,
            "200.0.0.0" to 5,
            "208.0.0.0" to 4,
        )
    }

    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "MeridianVpnWorker").apply { isDaemon = true }
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val uidPkgCacheLock = Any()
    private val uidPkgCache = LruCache<Int, String>(UID_CACHE_MAX_SIZE)

    @Volatile
    private var vpnInterface: ParcelFileDescriptor? = null

    @Volatile
    private var running = false

    @Volatile
    private var activeStackLabel: String = "MIPS"

    private val protectRefusedCount = AtomicInteger(0)
    private var packageReceiverRegistered = false

    private val connectivity by lazy {
        getSystemService(ConnectivityManager::class.java)
    }
    private val notificationManager by lazy {
        getSystemService(NotificationManager::class.java)
    }
    private val powerManager by lazy {
        getSystemService(PowerManager::class.java)
    }

    private val packageChangeReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val uid = intent?.getIntExtra(Intent.EXTRA_UID, -1) ?: -1
            synchronized(uidPkgCacheLock) {
                if (uid >= 0) {
                    uidPkgCache.remove(uid)
                } else {
                    uidPkgCache.evictAll()
                }
            }
        }
    }

    private val underlyingListener: (Network?, String) -> Unit = { network, label ->
        if (running) {
            if (Build.VERSION.SDK_INT in Build.VERSION_CODES.LOLLIPOP_MR1..Build.VERSION_CODES.P) {
                try {
                    setUnderlyingNetworks(network?.let { arrayOf(it) })
                } catch (_: Throwable) {
                }
            }
            Log.i(TAG, "underlying updated transport=$label hasNetwork=${network != null}")
        }
    }

    private var lastUpOnlyTickCount = 0

    private val trafficTicker = object : Runnable {
        override fun run() {
            if (!running || !VpnRuntimeState.speedNotificationEnabled) return
            val interactive = try {
                powerManager?.isInteractive ?: true
            } catch (_: Throwable) {
                true
            }
            if (interactive) {
                val posted = executeOnWorker {
                    if (!running || !VpnRuntimeState.speedNotificationEnabled) return@executeOnWorker
                    val speed = readSpeedSummary()
                    mainHandler.post {
                        if (running && VpnRuntimeState.speedNotificationEnabled) {
                            notificationManager?.notify(
                                NOTIFICATION_ID,
                                buildNotification(speed),
                            )
                        }
                    }
                }
                if (!posted) return
            }
            mainHandler.postDelayed(this, if (interactive) 1500L else 5000L)
        }
    }

    private fun executeOnWorker(block: () -> Unit): Boolean {
        if (worker.isShutdown) return false
        return try {
            worker.execute(block)
            true
        } catch (_: RejectedExecutionException) {
            false
        }
    }

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        val uiPrefs = getSharedPreferences(PREFS_UI, MODE_PRIVATE)
        VpnRuntimeState.speedNotificationEnabled =
            uiPrefs.getBoolean(KEY_SPEED_NOTIFICATION, VpnRuntimeState.speedNotificationEnabled)
        ensureNotificationChannel()
        registerNetworkWatcher()
        registerPackageWatcher()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                val stopGen = startGeneration.incrementAndGet()
                val posted = executeOnWorker {
                    stopVpnOnWorker(
                        expectedGen = stopGen,
                        nextState = VpnRunState.STOPPED,
                        error = "",
                        stopStartId = startId,
                        stopServiceWhenDone = true,
                    )
                }
                if (!posted) {
                    stopForegroundSafely()
                    stopSelf(startId)
                }
                return START_NOT_STICKY
            }
            ACTION_START -> {
                val json = intent.getStringExtra(EXTRA_OPTIONS_JSON)
                val options = if (!json.isNullOrBlank()) {
                    try {
                        VpnOptions.fromJson(json)
                    } catch (_: Throwable) {
                        VpnRuntimeState.lastOptions
                    }
                } else {
                    VpnRuntimeState.lastOptions
                }
                persistLastOptions(options)
                val gen = startGeneration.incrementAndGet()
                startForegroundWithState("正在启动 VPN…")
                val posted = executeOnWorker { startVpnInternal(options, gen, startId) }
                if (!posted) {
                    stopForegroundSafely()
                    stopSelf(startId)
                    return START_NOT_STICKY
                }
                return START_STICKY
            }
            else -> {
                // Always-on VPN or OS restart recovery path (cold start without MainActivity).
                val restored = loadLastOptions()
                val gen = startGeneration.incrementAndGet()
                startForegroundWithState("正在恢复 VPN 连接…")
                val posted = executeOnWorker {
                    if (gen != startGeneration.get()) return@executeOnWorker
                    if (!VpnRuntimeState.coreInitialized) {
                        val bootstrapped = bootstrapCoreForRecovery(gen)
                        if (!bootstrapped) {
                            if (gen == startGeneration.get()) {
                                VpnRuntimeState.update(
                                    VpnRunState.ERROR,
                                    "内核冷启动恢复失败，请打开应用完成恢复",
                                )
                                requestTileRefresh(applicationContext)
                                stopForegroundSafely()
                                stopSelf(startId)
                            }
                            return@executeOnWorker
                        }
                    }
                    startVpnInternal(restored, gen, startId)
                }
                if (!posted) {
                    stopForegroundSafely()
                    stopSelf(startId)
                    return START_NOT_STICKY
                }
                return START_STICKY
            }
        }
    }

    override fun onRevoke() {
        val stopGen = startGeneration.incrementAndGet()
        val posted = executeOnWorker {
            stopVpnOnWorker(
                expectedGen = stopGen,
                nextState = VpnRunState.REVOKED,
                error = "系统已收回 VPN 权限",
                stopStartId = null,
                stopServiceWhenDone = true,
            )
        }
        if (!posted) {
            VpnRuntimeState.update(VpnRunState.REVOKED, "系统已收回 VPN 权限")
            requestTileRefresh(applicationContext)
            stopForegroundSafely()
            stopSelf()
        }
        super.onRevoke()
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= TRIM_MEMORY_RUNNING_LOW) {
            CoreRuntime.safeForceGC("service_trim_$level")
        }
    }

    override fun onLowMemory() {
        super.onLowMemory()
        CoreRuntime.safeForceGC("service_low_memory")
    }

    override fun onDestroy() {
        val ownsGlobal = (activeInstance === this)
        if (ownsGlobal) {
            activeInstance = null
        }
        val stopGen = if (ownsGlobal) startGeneration.incrementAndGet() else -1
        mainHandler.removeCallbacks(trafficTicker)
        unregisterNetworkWatcher()
        unregisterPackageWatcher()
        if (ownsGlobal) {
            val posted = executeOnWorker {
                stopVpnOnWorker(
                    expectedGen = stopGen,
                    nextState = VpnRunState.STOPPED,
                    error = "",
                    stopStartId = null,
                    stopServiceWhenDone = false,
                )
            }
            if (!posted) {
                running = false
                closeVpnInterfaceSafely()
                clearUidCache()
                if (VpnRuntimeState.runState == VpnRunState.STARTED ||
                    VpnRuntimeState.runState == VpnRunState.STARTING ||
                    VpnRuntimeState.runState == VpnRunState.STOPPING
                ) {
                    VpnRuntimeState.update(VpnRunState.STOPPED)
                    requestTileRefresh(applicationContext)
                }
            }
        } else {
            // A newer MeridianVpnService instance already owns global state & startGeneration.
            // Never bump startGeneration or call Core.stopTun() from a dying stale instance.
            Log.i(TAG, "stale service instance onDestroy: skipping global stopGeneration bump")
            val posted = executeOnWorker {
                running = false
                closeVpnInterfaceSafely()
                clearUidCache()
            }
            if (!posted) {
                running = false
                closeVpnInterfaceSafely()
                clearUidCache()
            }
        }
        worker.shutdown()
        super.onDestroy()
    }

    private fun bootstrapCoreForRecovery(generation: Int): Boolean {
        return try {
            CoreRuntime.ensureLoaded(applicationContext)
            if (generation != startGeneration.get()) return false
            val homeDir = File(filesDir, "mihomo_home")
            val configFile = File(homeDir, "config.yaml")
            if (!configFile.isFile || configFile.length() == 0L) {
                Log.w(TAG, "cold recovery aborted: config.yaml missing or empty")
                return false
            }
            val initJson = JSONObject()
                .put("home-dir", homeDir.absolutePath)
                .put("version", Build.VERSION.SDK_INT)
                .toString()
            val setupJson = JSONObject().toString()
            val latch = CountDownLatch(1)
            val errRef = AtomicReference<String?>("timeout")
            Core.quickSetup(initJson, setupJson) { message ->
                errRef.set(message)
                latch.countDown()
            }
            val finished = latch.await(COLD_BOOTSTRAP_TIMEOUT_SEC, TimeUnit.SECONDS)
            if (!finished) {
                Log.w(TAG, "cold recovery timed out waiting for quickSetup")
                return false
            }
            val msg = errRef.get()
            val ok = msg.isNullOrEmpty()
            VpnRuntimeState.coreInitialized = ok
            if (ok) {
                AndroidNetworkObserver.syncDnsToCore()
                Log.i(TAG, "cold recovery quickSetup succeeded")
            } else {
                Log.w(TAG, "cold recovery quickSetup failed: $msg")
            }
            ok
        } catch (t: Throwable) {
            Log.e(TAG, "cold recovery exception: ${t.javaClass.simpleName}: ${t.message}")
            false
        }
    }

    private fun startVpnInternal(options: VpnOptions, generation: Int, startId: Int) {
        if (generation != startGeneration.get()) {
            Log.w(TAG, "startVpnInternal skipped stale gen=$generation current=${startGeneration.get()}")
            return
        }
        if (running || vpnInterface != null) {
            stopTunOnly()
            closeVpnInterfaceSafely()
        }
        VpnRuntimeState.lastOptions = options
        activeStackLabel = options.stack.uppercase(Locale.ROOT)
        VpnRuntimeState.update(VpnRunState.STARTING)

        try {
            check(VpnRuntimeState.coreInitialized) {
                "Mihomo 内核尚未初始化完成，无法建立 VPN 转发"
            }
            protectRefusedCount.set(0)
            var routeCount = 0
            // Match V1.0.1's real working behavior: only capture IPv6 when IPv6 is
            // explicitly enabled. Do not inject an IPv6 TUN address or ::/0 routes
            // on IPv4-only configs (even if V1.5.0 persisted blockIpv6WhenDisabled=true).
            val captureIpv6 = options.ipv6
            val builder = Builder()
                .setSession("Meridian VPN")
                .setMtu(options.mtu.coerceIn(1280, 9000))
                .setBlocking(false)
                .addAddress(IPV4_ADDR, IPV4_PREFIX)

            if (options.bypassPrivateRoutes) {
                for ((addr, prefix) in PUBLIC_IPV4_ROUTES) {
                    builder.addRoute(addr, prefix)
                    routeCount++
                }
                // Explicit route for virtual DNS inside excluded 172.16.0.0/12.
                builder.addRoute(IPV4_DNS, 32)
                routeCount++
            } else {
                builder.addRoute("0.0.0.0", 0)
                routeCount++
            }

            builder.addDnsServer(IPV4_DNS)

            if (captureIpv6) {
                builder.addAddress(IPV6_ADDR, IPV6_PREFIX)
                if (options.bypassPrivateRoutes) {
                    for ((addr, prefix) in PUBLIC_IPV6_ROUTES) {
                        builder.addRoute(addr, prefix)
                        routeCount++
                    }
                    builder.addRoute(IPV6_DNS, 128)
                    routeCount++
                } else {
                    builder.addRoute("::", 0)
                    routeCount++
                }
                builder.addDnsServer(IPV6_DNS)
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                builder.setMetered(false)
                if (options.systemProxy) {
                    val bypass = if (options.bypassPrivateRoutes) {
                        HTTP_PROXY_LOCAL_BYPASS
                    } else {
                        emptyList()
                    }
                    builder.setHttpProxy(
                        ProxyInfo.buildDirectProxy("127.0.0.1", options.port, bypass),
                    )
                }
            }

            if (options.allowBypass) {
                builder.allowBypass()
            }

            if (Build.VERSION.SDK_INT in Build.VERSION_CODES.LOLLIPOP_MR1..Build.VERSION_CODES.P) {
                val underlying = AndroidNetworkObserver.preferredNetwork()
                if (underlying != null) {
                    builder.setUnderlyingNetworks(arrayOf(underlying))
                }
            }

            applyPerAppAccessControl(builder, options)

            if (generation != startGeneration.get()) {
                Log.w(TAG, "startVpnInternal aborted before establish: stale gen=$generation current=${startGeneration.get()}")
                return
            }
            val pfd = builder.establish()
                ?: error(
                    "系统拒绝建立 VPN 接口（establish=null，请确认 VPN 授权且无其他 VPN 占用，sdk=${Build.VERSION.SDK_INT}, routes=$routeCount, ipv6=$captureIpv6）",
                )
            vpnInterface = pfd
            if (generation != startGeneration.get()) {
                Log.w(TAG, "startVpnInternal aborted after establish: stale gen=$generation current=${startGeneration.get()}")
                closeVpnInterfaceSafely()
                return
            }

            try {
                AndroidNetworkObserver.setAllowIpv6Dns(options.ipv6)
                AndroidNetworkObserver.syncDnsToCore()
            } catch (t: Throwable) {
                Log.w(TAG, "syncDnsToCore non-fatal error: ${t.javaClass.simpleName}")
            }

            val tunAddr = buildString {
                append("$IPV4_ADDR/$IPV4_PREFIX")
                if (captureIpv6) append(",$IPV6_ADDR/$IPV6_PREFIX")
            }
            val tunDns = if (options.dnsHijacking) {
                "0.0.0.0"
            } else {
                buildString {
                    append(IPV4_DNS)
                    if (options.ipv6) append(",$IPV6_DNS")
                }
            }
            val tunOptionsJson = options.toTunOptionsJson()

            // Final cancellation check while pfd is still owned by vpnInterface.
            if (generation != startGeneration.get()) {
                Log.w(TAG, "startVpnInternal aborted before detachFd: stale gen=$generation current=${startGeneration.get()}")
                closeVpnInterfaceSafely()
                return
            }

            Log.i(
                TAG,
                "starting TUN stack=${options.stack} cc=${options.congestionController} mtu=${options.mtu} " +
                    "ipv6=${options.ipv6} " +
                    "dnsHijack=${options.dnsHijacking} bypassPrivate=${options.bypassPrivateRoutes} " +
                    "access=${options.accessControlMode.key} routes=$routeCount sysProxy=${options.systemProxy} " +
                    "sdk=${Build.VERSION.SDK_INT}",
            )

            // Detach immediately before handing ownership to Go.
            // NEVER call adoptFd(fd).close() after Core.startTun() is entered:
            // Go's core/tun/tun.go:Start() unconditionally closes fd on every path.
            val fd = pfd.detachFd()
            vpnInterface = null
            check(fd > 0) { "无效的 TUN 文件描述符: $fd" }

            val ok = Core.startTun(
                fd = fd,
                protect = { sockFd ->
                    val protected = protect(sockFd)
                    if (!protected) {
                        val n = protectRefusedCount.incrementAndGet()
                        if (n <= 3 || n % 50 == 0) {
                            Log.w(TAG, "VpnService.protect refused count=$n")
                        }
                    }
                    protected
                },
                resolveUid = this::resolveUid,
                resolvePackage = this::resolvePackage,
                stack = options.stack,
                address = tunAddr,
                dns = tunDns,
                options = tunOptionsJson,
            )
            Log.i(TAG, "Core.startTun returned ok=$ok")
            check(ok) {
                "Mihomo 内核拒绝接管 TUN 文件描述符（stack=${options.stack}, fd=$fd, ipv6=$captureIpv6, dnsHijack=${options.dnsHijacking}, sdk=${Build.VERSION.SDK_INT}）"
            }
            if (generation != startGeneration.get()) {
                Log.w(TAG, "startVpnInternal superseded after startTun: stale gen=$generation current=${startGeneration.get()} ownsGlobal=${activeInstance === this}")
                if (activeInstance === this) {
                    stopTunOnly()
                }
                return
            }

            running = true
            VpnRuntimeState.update(VpnRunState.STARTED)
            requestTileRefresh(applicationContext)
            mainHandler.post {
                if (running && generation == startGeneration.get()) {
                    applySpeedNotificationPreference(VpnRuntimeState.speedNotificationEnabled)
                }
            }
        } catch (t: Throwable) {
            val diagMsg = if (!t.message.isNullOrBlank()) {
                "${t.javaClass.simpleName}: ${t.message}"
            } else {
                "启动 VPN 失败 (${t.javaClass.simpleName}, sdk=${Build.VERSION.SDK_INT})"
            }
            Log.e(TAG, "startVpnInternal failed: $diagMsg")
            closeVpnInterfaceSafely()
            if (generation == startGeneration.get()) {
                running = false
                stopTunOnly()
                clearUidCache()
                VpnRuntimeState.update(
                    VpnRunState.ERROR,
                    diagMsg,
                )
                requestTileRefresh(applicationContext)
                stopForegroundSafely()
                stopSelf(startId)
            }
        }
    }

    private fun applySpeedNotificationPreference(enabled: Boolean) {
        mainHandler.post {
            mainHandler.removeCallbacks(trafficTicker)
            if (!running) return@post
            if (enabled) {
                mainHandler.postDelayed(trafficTicker, 200L)
            } else {
                notificationManager?.notify(
                    NOTIFICATION_ID,
                    buildNotification("VPN 已连接 · $activeStackLabel"),
                )
            }
        }
    }

    private fun applyPerAppAccessControl(builder: Builder, options: VpnOptions) {
        val selfPkg = packageName
        when (options.accessControlMode) {
            VpnAccessControlMode.ALL -> {
                try {
                    builder.addDisallowedApplication(selfPkg)
                } catch (_: PackageManager.NameNotFoundException) {
                }
            }
            VpnAccessControlMode.REJECT -> {
                val excluded = LinkedHashSet<String>()
                excluded.add(selfPkg)
                excluded.addAll(options.accessControlPackages)
                for (pkg in excluded) {
                    try {
                        builder.addDisallowedApplication(pkg)
                    } catch (_: PackageManager.NameNotFoundException) {
                    }
                }
            }
            VpnAccessControlMode.ACCEPT -> {
                var added = 0
                for (pkg in options.accessControlPackages) {
                    if (pkg == selfPkg) continue
                    try {
                        builder.addAllowedApplication(pkg)
                        added++
                    } catch (_: PackageManager.NameNotFoundException) {
                    }
                }
                if (added == 0) {
                    // Fallback safely like V1.0.1 if allowlist had zero installed packages.
                    Log.w(TAG, "per-app allowlist matched 0 installed apps; falling back to self-exclude")
                    try {
                        builder.addDisallowedApplication(selfPkg)
                    } catch (_: PackageManager.NameNotFoundException) {
                    }
                }
            }
        }
    }

    private fun stopTunOnly() {
        if (!CoreRuntime.coreLoaded) return
        try {
            Core.stopTun()
        } catch (_: Throwable) {
        }
    }

    private fun closeVpnInterfaceSafely() {
        val pfd = vpnInterface
        vpnInterface = null
        if (pfd != null) {
            try {
                pfd.close()
            } catch (_: Throwable) {
            }
        }
    }

    private fun clearUidCache() {
        synchronized(uidPkgCacheLock) {
            uidPkgCache.evictAll()
        }
    }

    private fun stopForegroundSafely() {
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {
        }
    }

    private fun stopVpnOnWorker(
        expectedGen: Int,
        nextState: VpnRunState,
        error: String,
        stopStartId: Int?,
        stopServiceWhenDone: Boolean,
    ) {
        if (expectedGen != startGeneration.get()) return
        mainHandler.removeCallbacks(trafficTicker)
        if (running || VpnRuntimeState.runState == VpnRunState.STARTED) {
            VpnRuntimeState.update(VpnRunState.STOPPING)
        }
        running = false
        stopTunOnly()
        closeVpnInterfaceSafely()
        clearUidCache()
        if (expectedGen != startGeneration.get()) return
        stopForegroundSafely()
        VpnRuntimeState.update(nextState, error)
        requestTileRefresh(applicationContext)
        if (stopServiceWhenDone) {
            if (stopStartId != null) {
                stopSelf(stopStartId)
            } else {
                stopSelf()
            }
        }
    }

    private fun resolveUid(
        protocol: Int,
        source: InetSocketAddress,
        target: InetSocketAddress,
    ): Int {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return -1
        return try {
            connectivity?.getConnectionOwnerUid(protocol, source, target) ?: -1
        } catch (_: Throwable) {
            -1
        }
    }

    private fun resolvePackage(uid: Int): String {
        synchronized(uidPkgCacheLock) {
            uidPkgCache.get(uid)?.let { return it }
        }
        val name = try {
            packageManager.getPackagesForUid(uid)?.firstOrNull().orEmpty()
        } catch (_: Throwable) {
            ""
        }
        if (name.isNotEmpty()) {
            synchronized(uidPkgCacheLock) {
                uidPkgCache.put(uid, name)
            }
        }
        return name
    }

    private fun readSpeedSummary(): String {
        return try {
            val raw = Core.getTraffic(false)
            val obj = JSONObject(raw)
            val up = obj.optLong("up", 0L)
            val down = obj.optLong("down", 0L)
            if (up > 0L && down == 0L) {
                lastUpOnlyTickCount++
                if (lastUpOnlyTickCount == 5 || lastUpOnlyTickCount % 20 == 0) {
                    val tot = try {
                        JSONObject(Core.getTotalTraffic(false))
                    } catch (_: Throwable) {
                        null
                    }
                    Log.w(
                        TAG,
                        "traffic anomaly: up-only ticks=$lastUpOnlyTickCount " +
                            "up=${up}B/s down=${down}B/s " +
                            "totalUp=${tot?.optLong("up", -1L)} totalDown=${tot?.optLong("down", -1L)} " +
                            "protectRefused=${protectRefusedCount.get()}",
                    )
                }
            } else {
                lastUpOnlyTickCount = 0
            }
            "↑ ${formatBytes(up)}/s   ↓ ${formatBytes(down)}/s"
        } catch (_: Throwable) {
            "VPN 已连接"
        }
    }

    private fun formatBytes(bytes: Long): String {
        if (bytes < 1024) return "${bytes}B"
        val kb = bytes / 1024.0
        if (kb < 1024) return String.format(Locale.ROOT, "%.1fKB", kb)
        val mb = kb / 1024.0
        return String.format(Locale.ROOT, "%.2fMB", mb)
    }

    private fun registerNetworkWatcher() {
        AndroidNetworkObserver.start(applicationContext)
        AndroidNetworkObserver.addUnderlyingListener(underlyingListener)
    }

    private fun unregisterNetworkWatcher() {
        AndroidNetworkObserver.removeUnderlyingListener(underlyingListener)
    }

    private fun registerPackageWatcher() {
        if (packageReceiverRegistered) return
        try {
            val filter = IntentFilter().apply {
                addAction(Intent.ACTION_PACKAGE_ADDED)
                addAction(Intent.ACTION_PACKAGE_REMOVED)
                addAction(Intent.ACTION_PACKAGE_REPLACED)
                addDataScheme("package")
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(packageChangeReceiver, filter, RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(packageChangeReceiver, filter)
            }
            packageReceiverRegistered = true
        } catch (_: Throwable) {
        }
    }

    private fun unregisterPackageWatcher() {
        if (!packageReceiverRegistered) return
        try {
            unregisterReceiver(packageChangeReceiver)
        } catch (_: Throwable) {
        }
        packageReceiverRegistered = false
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Meridian VPN 服务状态",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "显示 VPN 运行状态、实时速率与快捷停止操作"
                setShowBadge(false)
            }
            notificationManager?.createNotificationChannel(channel)
        }
    }

    private fun startForegroundWithState(text: String) {
        val notification = buildNotification(text)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun buildNotification(contentText: String): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_NEW_TASK
        }
        val openPending = PendingIntent.getActivity(
            this,
            1001,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val stopIntent = Intent(this, MeridianVpnService::class.java).apply {
            action = ACTION_STOP
        }
        val stopPending = PendingIntent.getService(
            this,
            1002,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder
            .setSmallIcon(R.drawable.ic_stat_meridian)
            .setContentTitle("Meridian")
            .setContentText(contentText)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(openPending)
            .addAction(
                Notification.Action.Builder(
                    null,
                    "断开",
                    stopPending,
                ).build(),
            )
            .build()
    }

    private fun persistLastOptions(options: VpnOptions) {
        getSharedPreferences(PREFS_VPN, MODE_PRIVATE)
            .edit()
            .putString(KEY_LAST_OPTIONS, options.toJson())
            .apply()
    }

    private fun loadLastOptions(): VpnOptions {
        val raw = getSharedPreferences(PREFS_VPN, MODE_PRIVATE)
            .getString(KEY_LAST_OPTIONS, null)
            ?: return VpnOptions()
        return try {
            VpnOptions.fromJson(raw)
        } catch (_: Throwable) {
            VpnOptions()
        }
    }
}
