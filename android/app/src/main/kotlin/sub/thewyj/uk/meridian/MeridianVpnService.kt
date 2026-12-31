package sub.thewyj.uk.meridian

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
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
import android.util.Log
import com.follow.clash.core.Core
import java.net.InetSocketAddress
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import org.json.JSONObject

/**
 * Real Android native VpnService backed by locked `libclash.so`
 * (`FlClash v0.9.5` / `Mihomo v1.19.34`).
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

        private val HTTP_PROXY_LOCAL_BYPASS = listOf(
            "localhost",
            "*.local",
            "127.*",
            "10.*",
            "172.16.*",
            "172.17.*",
            "172.18.*",
            "172.19.*",
            "172.2*",
            "172.30.*",
            "172.31.*",
            "192.168.*",
        )

        // Exclude ULA (fc00::/7), link-local (fe80::/10), and multicast (ff00::/8)
        // when bypassing private routes with IPv6 enabled (matches CMFA).
        private val PUBLIC_IPV6_ROUTES = listOf(
            "::" to 1,
            "8000::" to 2,
            "c000::" to 3,
            "e000::" to 4,
            "f000::" to 5,
            "f800::" to 6,
            "fe00::" to 9,
            "fec0::" to 10,
        )

        // Bypass RFC1918 / loopback / link-local / multicast when enabled.
        private val PUBLIC_IPV4_ROUTES = listOf(
            "0.0.0.0" to 5,
            "8.0.0.0" to 7,
            "11.0.0.0" to 8,
            "12.0.0.0" to 6,
            "16.0.0.0" to 4,
            "32.0.0.0" to 3,
            "64.0.0.0" to 2,
            "128.0.0.0" to 3,
            "160.0.0.0" to 5,
            "168.0.0.0" to 6,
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
            "224.0.0.0" to 3,
        )
    }

    private val worker = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val uidPkgCache = ConcurrentHashMap<Int, String>()
    private var vpnInterface: ParcelFileDescriptor? = null
    private var running = false
    private val protectRefusedCount = AtomicInteger(0)
    private val startGeneration = AtomicInteger(0)

    private val connectivity by lazy {
        getSystemService(ConnectivityManager::class.java)
    }
    private val notificationManager by lazy {
        getSystemService(NotificationManager::class.java)
    }

    private val underlyingListener: (Network?, String) -> Unit = { network, label ->
        if (running) {
            // Only pin underlying networks on Android 5.1-9 (SDK 22-28).
            // On Android 10+ (incl. Android 17), ConnectivityService tracks the
            // active default underlying network automatically; pinning manually
            // can stall routing during Wi-Fi/cellular handovers (matches CMFA & FlClash).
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
            if (!running) return
            if (VpnRuntimeState.speedNotificationEnabled) {
                worker.execute {
                    val speed = readSpeedSummary()
                    if (running) {
                        mainHandler.post {
                            if (running) {
                                notificationManager?.notify(
                                    NOTIFICATION_ID,
                                    buildNotification(speed),
                                )
                            }
                        }
                    }
                }
            }
            mainHandler.postDelayed(this, 1500L)
        }
    }

    override fun onCreate() {
        super.onCreate()
        val uiPrefs = getSharedPreferences(PREFS_UI, MODE_PRIVATE)
        VpnRuntimeState.speedNotificationEnabled =
            uiPrefs.getBoolean(KEY_SPEED_NOTIFICATION, VpnRuntimeState.speedNotificationEnabled)
        ensureNotificationChannel()
        registerNetworkWatcher()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                startGeneration.incrementAndGet()
                stopVpnInternal()
                stopSelf()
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
                worker.execute { startVpnInternal(options, gen) }
                return START_STICKY
            }
            else -> {
                // Always-on VPN or OS restart recovery path.
                val restored = loadLastOptions()
                startForegroundWithState("正在恢复 VPN 连接…")
                if (!VpnRuntimeState.coreInitialized) {
                    VpnRuntimeState.update(
                        VpnRunState.ERROR,
                        "内核未初始化，请打开应用完成恢复",
                    )
                    stopSelf()
                    return START_NOT_STICKY
                }
                val gen = startGeneration.incrementAndGet()
                worker.execute { startVpnInternal(restored, gen) }
                return START_STICKY
            }
        }
    }

    override fun onRevoke() {
        startGeneration.incrementAndGet()
        stopVpnInternal(nextState = VpnRunState.REVOKED, error = "系统已收回 VPN 权限")
        stopSelf()
        super.onRevoke()
    }

    override fun onDestroy() {
        startGeneration.incrementAndGet()
        unregisterNetworkWatcher()
        stopVpnInternal()
        worker.shutdownNow()
        super.onDestroy()
    }

    private fun startVpnInternal(options: VpnOptions, generation: Int) {
        if (generation != startGeneration.get()) return
        if (running) {
            stopTunOnly()
        }
        VpnRuntimeState.lastOptions = options
        VpnRuntimeState.update(VpnRunState.STARTING)

        var detachedFd = -1
        try {
            check(VpnRuntimeState.coreInitialized) {
                "Mihomo 内核尚未初始化完成，无法建立 VPN 转发"
            }
            protectRefusedCount.set(0)
            var routeCount = 0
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

            if (options.ipv6) {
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

            if (generation != startGeneration.get()) return
            val pfd = builder.establish()
                ?: error("系统拒绝建立 VPN 接口（请先完成 VPN 授权）")
            if (generation != startGeneration.get()) {
                try {
                    pfd.close()
                } catch (_: Throwable) {
                }
                return
            }
            vpnInterface = pfd
            AndroidNetworkObserver.setAllowIpv6Dns(options.ipv6)
            AndroidNetworkObserver.syncDnsToCore()
            val fd = pfd.detachFd()
            detachedFd = fd
            vpnInterface = null

            val tunAddr = buildString {
                append("$IPV4_ADDR/$IPV4_PREFIX")
                if (options.ipv6) append(",$IPV6_ADDR/$IPV6_PREFIX")
            }
            val tunDns = if (options.dnsHijacking) {
                "0.0.0.0"
            } else {
                buildString {
                    append(IPV4_DNS)
                    if (options.ipv6) append(",$IPV6_DNS")
                }
            }

            if (generation != startGeneration.get()) {
                try {
                    ParcelFileDescriptor.adoptFd(detachedFd).close()
                } catch (_: Throwable) {
                }
                detachedFd = -1
                return
            }
            Log.i(
                TAG,
                "starting TUN stack=${options.stack} cc=${options.congestionController} mtu=${options.mtu} ipv6=${options.ipv6} " +
                    "dnsHijack=${options.dnsHijacking} bypassPrivate=${options.bypassPrivateRoutes} " +
                    "access=${options.accessControlMode.key} routes=$routeCount sysProxy=${options.systemProxy}",
            )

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
                options = options.toTunOptionsJson(),
            )
            Log.i(TAG, "Core.startTun returned ok=$ok")
            check(ok) { "Mihomo 内核拒绝接管 TUN 文件描述符" }
            detachedFd = -1 // Ownership transferred to Go core.
            if (generation != startGeneration.get()) {
                stopTunOnly()
                return
            }

            running = true
            VpnRuntimeState.update(VpnRunState.STARTED)
            mainHandler.post {
                if (running && generation == startGeneration.get()) {
                    notificationManager?.notify(
                        NOTIFICATION_ID,
                        buildNotification("VPN 已连接 · ${options.stack.uppercase(Locale.ROOT)}"),
                    )
                    mainHandler.removeCallbacks(trafficTicker)
                    mainHandler.postDelayed(trafficTicker, 1500L)
                }
            }
        } catch (t: Throwable) {
            Log.e(TAG, "startVpnInternal failed: ${t.javaClass.simpleName}: ${t.message}")
            running = false
            try {
                vpnInterface?.close()
            } catch (_: Throwable) {
            }
            vpnInterface = null
            if (detachedFd >= 0) {
                try {
                    ParcelFileDescriptor.adoptFd(detachedFd).close()
                } catch (_: Throwable) {
                }
            }
            stopTunOnly()
            VpnRuntimeState.update(
                VpnRunState.ERROR,
                t.message ?: "启动 VPN 失败",
            )
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
    }

    private fun applyPerAppAccessControl(builder: Builder, options: VpnOptions) {
        val selfPkg = packageName
        when (options.accessControlMode) {
            VpnAccessControlMode.ALL -> {
                // Always exclude ourselves to avoid traffic routing loops.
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
                    // Fail closed rather than silently routing all apps through VPN.
                    throw IllegalStateException("分应用允许列表未匹配到任何已安装应用，已取消启动 VPN")
                }
            }
        }
    }

    private fun stopTunOnly() {
        try {
            Core.stopTun()
        } catch (_: Throwable) {
        }
    }

    private fun stopVpnInternal(
        nextState: VpnRunState = VpnRunState.STOPPED,
        error: String = "",
    ) {
        mainHandler.removeCallbacks(trafficTicker)
        if (running || VpnRuntimeState.runState == VpnRunState.STARTED) {
            VpnRuntimeState.update(VpnRunState.STOPPING)
        }
        running = false
        stopTunOnly()
        try {
            vpnInterface?.close()
        } catch (_: Throwable) {
        }
        vpnInterface = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        VpnRuntimeState.update(nextState, error)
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
        val cached = uidPkgCache[uid]
        if (cached != null) return cached
        val name = try {
            packageManager.getPackagesForUid(uid)?.firstOrNull().orEmpty()
        } catch (_: Throwable) {
            ""
        }
        if (name.isNotEmpty()) uidPkgCache.putIfAbsent(uid, name)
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
