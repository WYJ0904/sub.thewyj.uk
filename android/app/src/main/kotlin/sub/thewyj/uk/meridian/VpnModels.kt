package sub.thewyj.uk.meridian

import java.security.SecureRandom
import java.util.concurrent.CopyOnWriteArraySet
import org.json.JSONArray
import org.json.JSONObject

enum class VpnRunState {
    STOPPED,
    STARTING,
    STARTED,
    STOPPING,
    REVOKED,
    ERROR,
}

enum class VpnAccessControlMode(val key: String) {
    ALL("all"),
    ACCEPT("accept"),
    REJECT("reject");

    companion object {
        fun fromKey(raw: String?): VpnAccessControlMode = when (raw?.lowercase()) {
            "accept", "allow" -> ACCEPT
            "reject", "deny", "exclude" -> REJECT
            else -> ALL
        }
    }
}

data class VpnOptions(
    val ipv6: Boolean = false,
    val blockIpv6WhenDisabled: Boolean = false,
    val dnsHijacking: Boolean = true,
    val allowBypass: Boolean = true,
    val bypassPrivateRoutes: Boolean = true,
    val mtu: Int = 9000,
    val stack: String = "mips",
    val accessControlMode: VpnAccessControlMode = VpnAccessControlMode.ALL,
    val accessControlPackages: List<String> = emptyList(),
    val systemProxy: Boolean = false,
    val port: Int = 17890,
    val congestionController: String = "cubic",
) {
    fun toTunOptionsJson(): String = JSONObject().apply {
        put("mtu", mtu.coerceIn(1280, 9000))
        put(
            "congestion-controller",
            congestionController.lowercase().takeIf {
                it in setOf("cubic", "reno", "bbr", "bbr3")
            } ?: "cubic",
        )
    }.toString()

    companion object {
        private val VALID_STACKS = setOf("mixed", "gvisor", "system", "mips")
        private val VALID_CC = setOf("cubic", "reno", "bbr", "bbr3")

        fun fromMap(map: Map<String, Any?>?): VpnOptions {
            if (map == null) return VpnOptions()
            val pkgs = (map["accessControlPackages"] as? List<*>)
                ?.mapNotNull { it?.toString()?.trim()?.takeIf(String::isNotEmpty) }
                ?: emptyList()
            return VpnOptions(
                ipv6 = map["ipv6"] as? Boolean ?: false,
                blockIpv6WhenDisabled = map["blockIpv6WhenDisabled"] as? Boolean ?: false,
                dnsHijacking = map["dnsHijacking"] as? Boolean ?: true,
                allowBypass = map["allowBypass"] as? Boolean ?: true,
                bypassPrivateRoutes = map["bypassPrivateRoutes"] as? Boolean ?: true,
                mtu = (map["mtu"] as? Number)?.toInt()?.coerceIn(1280, 9000) ?: 9000,
                stack = (map["stack"] as? String)?.lowercase()?.takeIf {
                    it in VALID_STACKS
                } ?: "mips",
                accessControlMode = VpnAccessControlMode.fromKey(map["accessControlMode"] as? String),
                accessControlPackages = pkgs,
                systemProxy = map["systemProxy"] as? Boolean ?: false,
                port = (map["port"] as? Number)?.toInt()?.coerceIn(1, 65535) ?: 17890,
                congestionController = (map["congestionController"] as? String)?.lowercase()?.takeIf {
                    it in VALID_CC
                } ?: "cubic",
            )
        }

        fun fromJson(raw: String): VpnOptions {
            val obj = JSONObject(raw)
            val arr = obj.optJSONArray("accessControlPackages") ?: JSONArray()
            val pkgs = buildList {
                for (i in 0 until arr.length()) {
                    val s = arr.optString(i).trim()
                    if (s.isNotEmpty()) add(s)
                }
            }
            val parsedStack = obj.optString("stack", "mips").lowercase()
            val parsedCc = obj.optString("congestionController", "cubic").lowercase()
            return VpnOptions(
                ipv6 = obj.optBoolean("ipv6", false),
                blockIpv6WhenDisabled = obj.optBoolean("blockIpv6WhenDisabled", false),
                dnsHijacking = obj.optBoolean("dnsHijacking", true),
                allowBypass = obj.optBoolean("allowBypass", true),
                bypassPrivateRoutes = obj.optBoolean("bypassPrivateRoutes", true),
                mtu = obj.optInt("mtu", 9000).coerceIn(1280, 9000),
                stack = if (parsedStack in VALID_STACKS) parsedStack else "mips",
                accessControlMode = VpnAccessControlMode.fromKey(obj.optString("accessControlMode")),
                accessControlPackages = pkgs,
                systemProxy = obj.optBoolean("systemProxy", false),
                port = obj.optInt("port", 17890).coerceIn(1, 65535),
                congestionController = if (parsedCc in VALID_CC) parsedCc else "cubic",
            )
        }
    }

    fun toJson(): String = JSONObject().apply {
        put("ipv6", ipv6)
        put("blockIpv6WhenDisabled", blockIpv6WhenDisabled)
        put("dnsHijacking", dnsHijacking)
        put("allowBypass", allowBypass)
        put("bypassPrivateRoutes", bypassPrivateRoutes)
        put("mtu", mtu)
        put("stack", stack)
        put("accessControlMode", accessControlMode.key)
        put("accessControlPackages", JSONArray(accessControlPackages))
        put("systemProxy", systemProxy)
        put("port", port)
        put("congestionController", congestionController)
    }.toString()
}

/**
 * Single source of truth for real Android VpnService runtime state shared
 * between [MeridianVpnService], [MeridianTileService], and Flutter [MainActivity].
 */
object VpnRuntimeState {
    @Volatile
    var runState: VpnRunState = VpnRunState.STOPPED
        private set

    @Volatile
    var lastError: String = ""
        private set

    @Volatile
    var activeNetworkLabel: String = "未监听"
        private set

    @Volatile
    var lastOptions: VpnOptions = VpnOptions()

    @Volatile
    var coreInitialized: Boolean = false

    @Volatile
    var speedNotificationEnabled: Boolean = false

    @Volatile
    var notificationsPreferred: Boolean = true

    private const val INTERNAL_TOKEN_TTL_MS = 30_000L
    private const val MAX_INTERNAL_TOKENS = 32

    private val listeners = CopyOnWriteArraySet<(VpnRunState, String) -> Unit>()
    private val internalTokens = java.util.concurrent.ConcurrentHashMap<String, Long>()
    private val tokenRng = SecureRandom()

    private fun monotonicMillis(): Long = System.nanoTime() / 1_000_000L

    private fun pruneExpiredTokens(nowMs: Long) {
        val it = internalTokens.entries.iterator()
        while (it.hasNext()) {
            val entry = it.next()
            if (nowMs >= entry.value) {
                it.remove()
            }
        }
    }

    fun issueInternalIntentToken(): String {
        val now = monotonicMillis()
        pruneExpiredTokens(now)
        if (internalTokens.size >= MAX_INTERNAL_TOKENS) {
            // Evict oldest expiring token instead of wiping valid pending tokens.
            val oldest = internalTokens.entries.minByOrNull { it.value }
            if (oldest != null) internalTokens.remove(oldest.key)
        }
        val bytes = ByteArray(16)
        tokenRng.nextBytes(bytes)
        val token = bytes.joinToString("") { "%02x".format(it) }
        internalTokens[token] = now + INTERNAL_TOKEN_TTL_MS
        return token
    }

    fun consumeInternalIntentToken(token: String?): Boolean {
        if (token.isNullOrEmpty()) return false
        val now = monotonicMillis()
        pruneExpiredTokens(now)
        val expiresAt = internalTokens.remove(token) ?: return false
        return now < expiresAt
    }

    fun addListener(listener: (VpnRunState, String) -> Unit) {
        listeners.add(listener)
    }

    fun removeListener(listener: (VpnRunState, String) -> Unit) {
        listeners.remove(listener)
    }

    fun update(state: VpnRunState, error: String = "") {
        runState = state
        lastError = error
        for (l in listeners) {
            try {
                l(state, error)
            } catch (_: Throwable) {
            }
        }
    }

    fun updateNetworkLabel(label: String) {
        if (label != activeNetworkLabel) {
            activeNetworkLabel = label
            for (l in listeners) {
                try {
                    l(runState, lastError)
                } catch (_: Throwable) {
                }
            }
        }
    }

    fun toEventMap(): Map<String, Any?> = mapOf(
        "type" to "vpn_state",
        "state" to runState.name.lowercase(),
        "running" to (runState == VpnRunState.STARTED),
        "error" to lastError,
        "network" to activeNetworkLabel,
    )
}
