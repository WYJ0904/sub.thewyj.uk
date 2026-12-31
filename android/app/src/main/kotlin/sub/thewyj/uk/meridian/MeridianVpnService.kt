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
import android.net.NetworkCapabilities
import android.net.ProxyInfo
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import com.follow.clash.core.Core
import java.net.InetSocketAddress
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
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

        private const val CHANNEL_ID = "meridian_vpn_status"
        private const val NOTIFICATION_ID = 10010
        private const val IPV4_ADDR = "172.19.0.1"
        private const val IPV4_PREFIX = 30
        private const val IPV4_DNS = "172.19.0.2"
        private const val IPV6_ADDR = "fdfe:dcba:9876::1"
        private const val IPV6_PREFIX = 126
        private const val IPV6_DNS = "fdfe:dcba:9876::2"
        private const val PREFS_VPN = "meridian_vpn_state"
        private const val KEY_LAST_OPTIONS = "last_options_json"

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
    private var networkCallbackRegistered = false

    private val connectivity by lazy {
        getSystemService(ConnectivityManager::class.java)
    }
    private val notificationManager by lazy {
        getSystemService(NotificationManager::class.java)
    }

    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            updateNetworkInfo(network)
            if (running) {
                try {
                    Core.resetNetwork()
                } catch (_: Throwable) {
                }
            }
        }

        override fun onLost(network: Network) {
            VpnRuntimeState.updateNetworkLabel("网络已断开")
        }

        override fun onCapabilitiesChanged(
            network: Network,
            capabilities: NetworkCapabilities,
        ) {
            updateNetworkInfo(network, capabilities)
        }
    }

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
        ensureNotificationChannel()
        registerNetworkWatcher()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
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
                startForegroundWithState("正在启动 VPN…")
                worker.execute { startVpnInternal(options) }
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
                worker.execute { startVpnInternal(restored) }
                return START_STICKY
            }
        }
    }

    override fun onRevoke() {
        stopVpnInternal(nextState = VpnRunState.REVOKED, error = "系统已收回 VPN 权限")
        stopSelf()
        super.onRevoke()
    }

    override fun onDestroy() {
        unregisterNetworkWatcher()
        stopVpnInternal()
        worker.shutdownNow()
        super.onDestroy()
    }

    private fun startVpnInternal(options: VpnOptions) {
        if (running) {
            stopTunOnly()
        }
        VpnRuntimeState.lastOptions = options
        VpnRuntimeState.update(VpnRunState.STARTING)

        try {
            val builder = Builder()
                .setSession("Meridian VPN")
                .setMtu(options.mtu.coerceIn(1280, 9000))
                .setBlocking(false)
                .addAddress(IPV4_ADDR, IPV4_PREFIX)

            if (options.bypassPrivateRoutes) {
                for ((addr, prefix) in PUBLIC_IPV4_ROUTES) {
                    builder.addRoute(addr, prefix)
                }
            } else {
                builder.addRoute("0.0.0.0", 0)
            }

            builder.addDnsServer(IPV4_DNS)

            if (options.ipv6) {
                builder.addAddress(IPV6_ADDR, IPV6_PREFIX)
                builder.addRoute("::", 0)
                builder.addDnsServer(IPV6_DNS)
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                builder.setMetered(false)
                if (options.systemProxy) {
                    builder.setHttpProxy(
                        ProxyInfo.buildDirectProxy("127.0.0.1", options.port),
                    )
                }
            }

            if (options.allowBypass) {
                builder.allowBypass()
            }

            applyPerAppAccessControl(builder, options)

            val pfd = builder.establish()
                ?: error("系统拒绝建立 VPN 接口（请先完成 VPN 授权）")
            vpnInterface = pfd
            val fd = pfd.detachFd()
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

            val ok = Core.startTun(
                fd = fd,
                protect = this::protect,
                resolveUid = this::resolveUid,
                resolvePackage = this::resolvePackage,
                stack = options.stack,
                address = tunAddr,
                dns = tunDns,
                options = options.toTunOptionsJson(),
            )
            check(ok) { "Mihomo 内核拒绝接管 TUN 文件描述符" }

            running = true
            VpnRuntimeState.update(VpnRunState.STARTED)
            mainHandler.post {
                notificationManager?.notify(
                    NOTIFICATION_ID,
                    buildNotification("VPN 已连接 · ${options.stack.uppercase(Locale.ROOT)}"),
                )
                mainHandler.removeCallbacks(trafficTicker)
                mainHandler.postDelayed(trafficTicker, 1500L)
            }
        } catch (t: Throwable) {
            running = false
            try {
                vpnInterface?.close()
            } catch (_: Throwable) {
            }
            vpnInterface = null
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
                    // Fallback safely if allowlist had zero installed packages.
                    try {
                        builder.addDisallowedApplication(selfPkg)
                    } catch (_: PackageManager.NameNotFoundException) {
                    }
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
        if (networkCallbackRegistered) return
        try {
            connectivity?.registerDefaultNetworkCallback(networkCallback)
            networkCallbackRegistered = true
        } catch (_: Throwable) {
        }
    }

    private fun unregisterNetworkWatcher() {
        if (!networkCallbackRegistered) return
        try {
            connectivity?.unregisterNetworkCallback(networkCallback)
        } catch (_: Throwable) {
        }
        networkCallbackRegistered = false
    }

    private fun updateNetworkInfo(
        network: Network,
        caps: NetworkCapabilities? = null,
    ) {
        val c = caps ?: connectivity?.getNetworkCapabilities(network)
        val label = when {
            c == null -> "未知网络"
            c.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "Wi-Fi"
            c.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "蜂窝网络"
            c.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "以太网"
            else -> "其他网络"
        }
        VpnRuntimeState.updateNetworkLabel(label)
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
