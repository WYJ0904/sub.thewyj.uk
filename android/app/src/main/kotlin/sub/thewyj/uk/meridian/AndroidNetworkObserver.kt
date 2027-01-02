package sub.thewyj.uk.meridian

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import com.follow.clash.core.Core
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArraySet

private data class UnderlyingNetworkInfo(
    @Volatile var losingUntilMillis: Long = 0L,
    @Volatile var dnsList: List<InetAddress> = emptyList(),
) {
    val priorityPenalty: Int
        get() = if (losingUntilMillis > System.currentTimeMillis()) 10 else 0
}

/**
 * Observes underlying **non-VPN** networks so Mihomo's `system` DNS resolver
 * receives real upstream DNS servers on Android (which has no `/etc/resolv.conf`)
 * and so `Core.resetNetwork()` fires only when the physical network changes,
 * never when our own VPN interface comes up.
 *
 * Logging policy: never emit IP addresses, DNS server literals, hostnames, or
 * user/subscription data — only counts, transport labels, and state transitions.
 */
object AndroidNetworkObserver {
    private const val TAG = "MeridianVpn"
    private const val DNS_PORT = 53
    private const val DNS_UPDATE_DELAY_MILLIS = 200L

    private val networkInfos = ConcurrentHashMap<Network, UnderlyingNetworkInfo>()
    private val underlyingListeners = CopyOnWriteArraySet<(Network?, String) -> Unit>()

    @Volatile
    private var appContext: Context? = null

    @Volatile
    private var connectivity: ConnectivityManager? = null

    @Volatile
    private var currentDnsList: List<String> = emptyList()

    @Volatile
    private var currentNetwork: Network? = null

    @Volatile
    private var lastNonNullNetwork: Network? = null

    @Volatile
    private var wentOffline: Boolean = false

    @Volatile
    private var currentLabel: String = "未监听"

    @Volatile
    private var started = false

    @Volatile
    private var allowIpv6Dns = false

    fun setAllowIpv6Dns(allow: Boolean) {
        if (allowIpv6Dns != allow) {
            allowIpv6Dns = allow
            // Recompute synchronously so an immediate syncDnsToCore() never sees
            // stale DNS entries filtered under the previous IPv6 setting.
            currentDnsList = collectPreferredDnsList()
            if (started) {
                handler.post { evaluatePreferredNetwork(forceDnsSync = true) }
            }
        }
    }

    private val handler by lazy {
        Handler(HandlerThread("MeridianNetObserver").apply { start() }.looper)
    }

    private val updateRunnable = Runnable { evaluatePreferredNetwork(forceDnsSync = false) }

    private val request by lazy {
        NetworkRequest.Builder().apply {
            addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                addCapability(NetworkCapabilities.NET_CAPABILITY_FOREGROUND)
            }
            addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
        }.build()
    }

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            val lp = try {
                connectivity?.getLinkProperties(network)
            } catch (_: Throwable) {
                null
            }
            networkInfos[network] = UnderlyingNetworkInfo(
                dnsList = lp?.dnsServers.orEmpty(),
            )
            scheduleEvaluate()
        }

        override fun onLosing(network: Network, maxMsToLive: Int) {
            val info = networkInfos[network] ?: return
            info.losingUntilMillis = System.currentTimeMillis() + maxMsToLive
            scheduleEvaluate()
            if (maxMsToLive > 0) {
                handler.postDelayed({
                    if (networkInfos.containsKey(network)) {
                        evaluatePreferredNetwork(forceDnsSync = false)
                    }
                }, maxMsToLive.toLong() + 50L)
            }
        }

        override fun onLost(network: Network) {
            networkInfos.remove(network)
            scheduleEvaluate()
        }

        override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
            val info = networkInfos.computeIfAbsent(network) { UnderlyingNetworkInfo() }
            info.dnsList = linkProperties.dnsServers
            scheduleEvaluate()
        }

        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
            if (!networkInfos.containsKey(network)) {
                val lp = try {
                    connectivity?.getLinkProperties(network)
                } catch (_: Throwable) {
                    null
                }
                networkInfos[network] = UnderlyingNetworkInfo(
                    dnsList = lp?.dnsServers.orEmpty(),
                )
            }
            scheduleEvaluate()
        }
    }

    fun addUnderlyingListener(listener: (Network?, String) -> Unit) {
        underlyingListeners.add(listener)
    }

    fun removeUnderlyingListener(listener: (Network?, String) -> Unit) {
        underlyingListeners.remove(listener)
    }

    fun preferredNetwork(): Network? = currentNetwork

    fun currentNetworkLabel(): String = currentLabel

    @Synchronized
    fun start(context: Context) {
        if (started) return
        appContext = context.applicationContext
        val cm = appContext?.getSystemService(ConnectivityManager::class.java)
        connectivity = cm
        if (cm == null) {
            Log.w(TAG, "network observer unavailable: ConnectivityManager is null")
            return
        }
        try {
            // Seed currently active non-VPN network if available so DNS is ready before callback.
            val active = cm.activeNetwork
            if (active != null) {
                val caps = cm.getNetworkCapabilities(active)
                if (caps != null && !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) {
                    val lp = cm.getLinkProperties(active)
                    networkInfos[active] = UnderlyingNetworkInfo(
                        dnsList = lp?.dnsServers.orEmpty(),
                    )
                }
            }
            cm.registerNetworkCallback(request, callback)
            started = true
            handler.post { evaluatePreferredNetwork(forceDnsSync = true) }
            Log.i(TAG, "network observer started (seeded=${networkInfos.size})")
        } catch (t: Throwable) {
            Log.w(TAG, "network observer start failed: ${t.javaClass.simpleName}")
        }
    }

    /**
     * Immediately pushes the currently observed upstream DNS server list to
     * Mihomo (e.g. right after `quickSetup` or right before `startTun`).
     */
    fun syncDnsToCore() {
        val fresh = collectPreferredDnsList()
        val dnsList = if (fresh.isNotEmpty()) {
            currentDnsList = fresh
            fresh
        } else {
            currentDnsList
        }
        if (dnsList.isEmpty()) {
            Log.w(TAG, "syncDnsToCore skipped: no non-VPN DNS servers observed yet")
            return
        }
        if (!CoreRuntime.coreLoaded) return
        try {
            Core.updateDNS(dnsList.joinToString(","))
            Log.i(TAG, "syncDnsToCore applied count=${dnsList.size} transport=$currentLabel")
        } catch (t: Throwable) {
            Log.w(TAG, "syncDnsToCore failed: ${t.javaClass.simpleName}")
        }
    }

    private fun scheduleEvaluate() {
        handler.removeCallbacks(updateRunnable)
        handler.postDelayed(updateRunnable, DNS_UPDATE_DELAY_MILLIS)
    }

    private fun collectPreferredDnsList(): List<String> {
        val preferred = networkInfos.entries.minByOrNull(::networkPriority) ?: return emptyList()
        return preferred.value.dnsList
            .mapNotNull { it.asSocketAddressTextOrNull(DNS_PORT) }
            .distinct()
    }

    private fun networkPriority(entry: Map.Entry<Network, UnderlyingNetworkInfo>): Int {
        val caps = try {
            connectivity?.getNetworkCapabilities(entry.key)
        } catch (_: Throwable) {
            null
        }
        val basePriority = when {
            caps == null -> 100
            caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> 90
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> 0
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> 1
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                caps.hasTransport(NetworkCapabilities.TRANSPORT_USB) -> 2
            caps.hasTransport(NetworkCapabilities.TRANSPORT_BLUETOOTH) -> 3
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> 4
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM &&
                caps.hasTransport(NetworkCapabilities.TRANSPORT_SATELLITE) -> 5
            else -> 20
        }
        val unvalidatedPenalty = if (
            caps != null && !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
        ) {
            50
        } else {
            0
        }
        return basePriority + unvalidatedPenalty + entry.value.priorityPenalty
    }

    private fun transportLabel(network: Network?): String {
        if (network == null) return "网络已断开"
        val caps = try {
            connectivity?.getNetworkCapabilities(network)
        } catch (_: Throwable) {
            null
        }
        return when {
            caps == null -> "未知网络"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "Wi-Fi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "蜂窝网络"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "以太网"
            else -> "其他网络"
        }
    }

    @Synchronized
    private fun evaluatePreferredNetwork(forceDnsSync: Boolean) {
        val preferred = networkInfos.entries.minByOrNull(::networkPriority)
        val nextNetwork = preferred?.key
        val nextLabel = transportLabel(nextNetwork)
        val nextDnsList = preferred?.value?.dnsList.orEmpty()
            .mapNotNull { it.asSocketAddressTextOrNull(DNS_PORT) }
            .distinct()

        val labelChanged = nextLabel != currentLabel
        currentLabel = nextLabel
        VpnRuntimeState.updateNetworkLabel(nextLabel)

        val dnsChanged = nextDnsList != currentDnsList
        if (dnsChanged || (forceDnsSync && nextDnsList.isNotEmpty())) {
            currentDnsList = nextDnsList
            if (VpnRuntimeState.coreInitialized && CoreRuntime.coreLoaded) {
                try {
                    Core.updateDNS(nextDnsList.joinToString(","))
                    Log.i(TAG, "updated core system DNS count=${nextDnsList.size} transport=$nextLabel")
                } catch (t: Throwable) {
                    Log.w(TAG, "Core.updateDNS failed: ${t.javaClass.simpleName}")
                }
            }
        }

        val networkChanged = currentNetwork != nextNetwork
        val reconnectedAfterDrop = nextNetwork != null && wentOffline
        val switchedPhysical = nextNetwork != null &&
            lastNonNullNetwork != null &&
            lastNonNullNetwork != nextNetwork
        if (reconnectedAfterDrop || switchedPhysical) {
            if (VpnRuntimeState.coreInitialized && CoreRuntime.coreLoaded) {
                try {
                    Core.resetNetwork()
                    Log.i(
                        TAG,
                        "underlying network handover -> resetNetwork transport=$nextLabel " +
                            "afterDrop=$reconnectedAfterDrop",
                    )
                } catch (_: Throwable) {
                }
            }
        }
        if (nextNetwork == null) {
            wentOffline = true
        } else {
            wentOffline = false
            lastNonNullNetwork = nextNetwork
        }
        currentNetwork = nextNetwork

        if (networkChanged || labelChanged) {
            for (listener in underlyingListeners) {
                try {
                    listener(nextNetwork, nextLabel)
                } catch (_: Throwable) {
                }
            }
        }
    }

    private fun InetAddress.asSocketAddressTextOrNull(port: Int): String? = when (this) {
        is Inet6Address -> {
            if (!allowIpv6Dns || isLinkLocalAddress) {
                null
            } else {
                val raw = hostAddress ?: return null
                // Strip any interface zone suffix that Mihomo's DNS client cannot dial.
                val clean = raw.substringBefore('%')
                "[$clean]:$port"
            }
        }
        is Inet4Address -> hostAddress?.let { "$it:$port" }
        else -> null
    }
}
