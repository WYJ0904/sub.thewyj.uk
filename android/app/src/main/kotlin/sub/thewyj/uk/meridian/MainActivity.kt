package sub.thewyj.uk.meridian

import android.Manifest
import android.app.Activity
import android.app.ActivityManager
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.OpenableColumns
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import com.follow.clash.core.Core
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONObject

class MainActivity : FlutterActivity() {
    companion object {
        const val ACTION_START_VPN = "sub.thewyj.uk.meridian.ACTION_START"
        const val ACTION_STOP_VPN = "sub.thewyj.uk.meridian.ACTION_STOP"
        const val ACTION_TOGGLE_VPN = "sub.thewyj.uk.meridian.ACTION_TOGGLE"
        const val EXTRA_INTERNAL_TOKEN = "sub.thewyj.uk.meridian.EXTRA_INTERNAL_TOKEN"
        private const val REQ_VPN_PREPARE = 9010
        private const val REQ_NOTIF_PERM = 9011
        private const val REQ_PICK_FILE = 9012
        private const val REQ_SAVE_FILE = 9013
        private const val REQ_SCAN_QR = 9014
        private const val KEYSTORE_ALIAS = "sub.thewyj.uk.meridian.cred_key_v1"
        private const val MAX_SAF_BYTES = 24 * 1024 * 1024
        private const val PREFS_VPN = "meridian_vpn_state"
        private const val KEY_LAST_OPTIONS = "last_options_json"
        private const val PICKED_IMPORTS_TTL_MS = 60L * 60L * 1000L
    }

    private val uiPrefsChannelName = "sub.thewyj.uk.meridian/ui_prefs"
    private val coreBridgeChannelName = "sub.thewyj.uk.meridian/core_bridge"
    private val coreEventsChannelName = "sub.thewyj.uk.meridian/core_events"
    private val platformIoChannelName = "sub.thewyj.uk.meridian/platform_io"
    private val appUpdateChannelName = "sub.thewyj.uk.meridian/app_update"
    private val prefsName = "meridian_ui_prefs"

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioPool get() = CoreRuntime.ioPool

    private var eventSink: EventChannel.EventSink? = null
    private var pendingExternalAction: String? = null
    private var myListenerGen: Long = 0L
    private var pendingVpnPrepareResult: MethodChannel.Result? = null
    private var pendingPickFileResult: MethodChannel.Result? = null
    private var pendingSaveFileResult: MethodChannel.Result? = null
    private var pendingSaveFileBytes: ByteArray? = null
    private var pendingScanQrResult: MethodChannel.Result? = null

    private val vpnStateListener: (VpnRunState, String) -> Unit = { _, _ ->
        emitEvent(VpnRuntimeState.toEventMap())
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val prefs = getSharedPreferences(prefsName, Context.MODE_PRIVATE)
        applyHideRecentsPreference(prefs.getBoolean("hide_recents", false))
        ioPool.execute { prunePickedImports() }

        // Preserve Task 06/08/09 UI & node preference channel verbatim.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, uiPrefsChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getString" -> {
                        val key = call.argument<String>("key")
                        result.success(if (key == null) null else prefs.getString(key, null))
                    }
                    "setString" -> {
                        val key = call.argument<String>("key")
                        val value = call.argument<String>("value")
                        if (key == null) {
                            result.error("INVALID_KEY", "Preference key is null", null)
                        } else {
                            prefs.edit().apply {
                                if (value == null) remove(key) else putString(key, value)
                            }.apply()
                            result.success(true)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, coreEventsChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    VpnRuntimeState.addListener(vpnStateListener)
                    emitEvent(VpnRuntimeState.toEventMap())
                    if (CoreRuntime.coreLoaded) {
                        registerCoreEventListener()
                    }
                    val buffered = pendingExternalAction
                    if (buffered != null) {
                        pendingExternalAction = null
                        emitEvent(mapOf("type" to "external_action", "action" to buffered))
                    }
                }

                override fun onCancel(arguments: Any?) {
                    VpnRuntimeState.removeListener(vpnStateListener)
                    unregisterCoreEventListenerIfOwned()
                    eventSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, coreBridgeChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "initCore" -> ioPool.execute {
                        try {
                            ensureCoreLoaded()
                            val homeDir = File(filesDir, "mihomo_home").apply { mkdirs() }
                            mainHandler.post {
                                result.success(
                                    mapOf(
                                        "loaded" to true,
                                        "homeDir" to homeDir.absolutePath,
                                        "sdkInt" to Build.VERSION.SDK_INT,
                                    ),
                                )
                            }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error("CORE_INIT_ERROR", t.message, null)
                            }
                        }
                    }
                    "quickSetup" -> {
                        val rawInitJson = call.argument<String>("initParams") ?: "{}"
                        val initJson = CoreRuntime.ensureSdkVersionInInitJson(
                            rawInitJson,
                            Build.VERSION.SDK_INT,
                        )
                        val setupJson = call.argument<String>("setupParams") ?: "{}"
                        ioPool.execute {
                            try {
                                ensureCoreLoaded()
                                Core.quickSetup(initJson, setupJson) { message ->
                                    val ok = message.isNullOrEmpty()
                                    VpnRuntimeState.coreInitialized = ok
                                    if (ok) {
                                        AndroidNetworkObserver.syncDnsToCore()
                                        Log.i("MeridianVpn", "quickSetup succeeded")
                                    } else {
                                        Log.w("MeridianVpn", "quickSetup failed: $message")
                                    }
                                    mainHandler.post { result.success(message) }
                                }
                            } catch (t: Throwable) {
                                mainHandler.post {
                                    result.error("QUICK_SETUP_ERROR", t.message, null)
                                }
                            }
                        }
                    }
                    "invokeMethod" -> {
                        val payload = call.argument<String>("payload") ?: "{}"
                        ioPool.execute {
                            try {
                                ensureCoreLoaded()
                                Core.invokeMethod(payload) { bytes ->
                                    mainHandler.post {
                                        result.success(bytes?.decodeToString())
                                    }
                                }
                            } catch (t: Throwable) {
                                mainHandler.post {
                                    result.error("CORE_RPC_ERROR", t.message, null)
                                }
                            }
                        }
                    }
                    "startListener" -> ioPool.execute {
                        try {
                            ensureCoreLoaded()
                            Core.startListener()
                            mainHandler.post { result.success(true) }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error("LISTENER_ERROR", t.message, null)
                            }
                        }
                    }
                    "stopListener" -> ioPool.execute {
                        try {
                            ensureCoreLoaded()
                            Core.stopListener()
                            mainHandler.post { result.success(true) }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error("LISTENER_ERROR", t.message, null)
                            }
                        }
                    }
                    "getTraffic" -> {
                        val onlyProxy = call.argument<Boolean>("onlyProxy") ?: false
                        ioPool.execute {
                            val raw = if (CoreRuntime.coreLoaded) {
                                try {
                                    Core.getTraffic(onlyProxy)
                                } catch (_: Throwable) {
                                    "{\"up\":0,\"down\":0}"
                                }
                            } else {
                                "{\"up\":0,\"down\":0}"
                            }
                            mainHandler.post { result.success(raw) }
                        }
                    }
                    "getTotalTraffic" -> {
                        val onlyProxy = call.argument<Boolean>("onlyProxy") ?: false
                        ioPool.execute {
                            val raw = if (CoreRuntime.coreLoaded) {
                                try {
                                    Core.getTotalTraffic(onlyProxy)
                                } catch (_: Throwable) {
                                    "{\"up\":0,\"down\":0}"
                                }
                            } else {
                                "{\"up\":0,\"down\":0}"
                            }
                            mainHandler.post { result.success(raw) }
                        }
                    }
                    "resetNetwork" -> ioPool.execute {
                        try {
                            if (CoreRuntime.coreLoaded) Core.resetNetwork()
                            mainHandler.post { result.success(true) }
                        } catch (t: Throwable) {
                            mainHandler.post { result.error("RESET_ERROR", t.message, null) }
                        }
                    }
                    "prepareVpn" -> {
                        val prepareIntent = try {
                            VpnService.prepare(this)
                        } catch (t: Throwable) {
                            result.error("VPN_PREPARE_FAILED", t.message ?: "无法调用系统 VPN 授权界面", null)
                            return@setMethodCallHandler
                        }
                        if (prepareIntent == null) {
                            result.success(true)
                        } else {
                            pendingVpnPrepareResult?.success(false)
                            pendingVpnPrepareResult = result
                            try {
                                @Suppress("DEPRECATION")
                                startActivityForResult(prepareIntent, REQ_VPN_PREPARE)
                            } catch (t: Throwable) {
                                pendingVpnPrepareResult = null
                                result.error("VPN_PREPARE_FAILED", t.message ?: "无法打开系统 VPN 授权界面", null)
                            }
                        }
                    }
                    "startVpn" -> {
                        requestNotificationPermissionIfNeeded()
                        val options = VpnOptions.fromMap(call.arguments as? Map<String, Any?>)
                        val prepareIntent = try {
                            VpnService.prepare(this)
                        } catch (t: Throwable) {
                            result.success(
                                mapOf(
                                    "started" to false,
                                    "needsPermission" to false,
                                    "message" to (t.message ?: "无法查询系统 VPN 授权状态"),
                                ),
                            )
                            return@setMethodCallHandler
                        }
                        if (prepareIntent != null) {
                            result.success(
                                mapOf(
                                    "started" to false,
                                    "needsPermission" to true,
                                    "message" to "需要授予 Android VPN 权限",
                                ),
                            )
                        } else {
                            val intent = Intent(this, MeridianVpnService::class.java).apply {
                                action = MeridianVpnService.ACTION_START
                                putExtra(MeridianVpnService.EXTRA_OPTIONS_JSON, options.toJson())
                            }
                            try {
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                    startForegroundService(intent)
                                } else {
                                    startService(intent)
                                }
                                result.success(mapOf("started" to true, "needsPermission" to false))
                            } catch (t: Throwable) {
                                result.success(
                                    mapOf(
                                        "started" to false,
                                        "needsPermission" to false,
                                        "message" to (t.message ?: "启动前台 VPN 服务失败"),
                                    ),
                                )
                            }
                        }
                    }
                    "stopVpn" -> {
                        MeridianVpnService.requestStop(applicationContext)
                        result.success(true)
                    }
                    "getLastVpnOptions" -> {
                        val raw = getSharedPreferences(PREFS_VPN, Context.MODE_PRIVATE)
                            .getString(KEY_LAST_OPTIONS, null)
                        result.success(raw)
                    }
                    "saveVpnOptions" -> {
                        val raw = call.argument<String>("optionsJson")
                        if (raw.isNullOrBlank()) {
                            result.error("INVALID_OPTIONS", "optionsJson is empty", null)
                        } else {
                            val normalized = try {
                                VpnOptions.fromJson(raw).toJson()
                            } catch (t: Throwable) {
                                result.error("INVALID_OPTIONS", t.message, null)
                                return@setMethodCallHandler
                            }
                            getSharedPreferences(PREFS_VPN, Context.MODE_PRIVATE)
                                .edit()
                                .putString(KEY_LAST_OPTIONS, normalized)
                                .apply()
                            result.success(true)
                        }
                    }
                    "getAppDirs" -> {
                        val noBackup = noBackupFilesDir.apply { mkdirs() }
                        val files = filesDir.apply { mkdirs() }
                        val cache = cacheDir.apply { mkdirs() }
                        result.success(
                            mapOf(
                                "noBackupDir" to noBackup.absolutePath,
                                "filesDir" to files.absolutePath,
                                "cacheDir" to cache.absolutePath,
                            ),
                        )
                    }
                    "isIgnoringBatteryOptimizations" -> {
                        val ignoring = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            try {
                                getSystemService(PowerManager::class.java)
                                    ?.isIgnoringBatteryOptimizations(packageName) ?: false
                            } catch (_: Throwable) {
                                false
                            }
                        } else {
                            true
                        }
                        result.success(ignoring)
                    }
                    "getVpnState" -> result.success(VpnRuntimeState.toEventMap())
                    "getInstalledApps" -> {
                        val includeSystem = call.argument<Boolean>("includeSystem") ?: false
                        ioPool.execute {
                            val apps = queryInstalledApps(includeSystem)
                            mainHandler.post { result.success(apps) }
                        }
                    }
                    "getConfigDir" -> {
                        val homeDir = File(filesDir, "mihomo_home").apply { mkdirs() }
                        result.success(homeDir.absolutePath)
                    }
                    "openBatterySettings" -> {
                        try {
                            val i = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                            startActivity(i)
                            result.success(true)
                        } catch (_: Throwable) {
                            try {
                                val fallback = Intent(
                                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    Uri.fromParts("package", packageName, null),
                                )
                                startActivity(fallback)
                                result.success(true)
                            } catch (_: Throwable) {
                                result.success(false)
                            }
                        }
                    }
                    "getDevicePrefState" -> {
                        val nm = getSystemService(android.app.NotificationManager::class.java)
                        val systemAllowed = nm?.areNotificationsEnabled() ?: true
                        val runtimeGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                                PackageManager.PERMISSION_GRANTED
                        } else {
                            true
                        }
                        val notifGranted = runtimeGranted && systemAllowed
                        val speedPref = prefs.getBoolean("speed_notification", false)
                        VpnRuntimeState.speedNotificationEnabled = speedPref
                        val hideRecentsPref = prefs.getBoolean("hide_recents", false)
                        val notifyPref = prefs.getBoolean("notify_preferred", true)
                        VpnRuntimeState.notificationsPreferred = notifyPref
                        result.success(
                            mapOf(
                                "notificationsGranted" to notifGranted,
                                "notificationsSystemEnabled" to systemAllowed,
                                "notificationsRuntimeGranted" to runtimeGranted,
                                "notificationsRequiresPermission" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU),
                                "notificationsPreferred" to notifyPref,
                                "speedNotificationEnabled" to speedPref,
                                "hideRecentsEnabled" to hideRecentsPref,
                            ),
                        )
                    }
                    "setNotificationEnabled" -> {
                        val desired = call.argument<Boolean>("enabled") ?: true
                        prefs.edit().putBoolean("notify_preferred", desired).apply()
                        VpnRuntimeState.notificationsPreferred = desired
                        val nm = getSystemService(android.app.NotificationManager::class.java)
                        val systemAllowed = nm?.areNotificationsEnabled() ?: true
                        val runtimeGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                                PackageManager.PERMISSION_GRANTED
                        } else {
                            true
                        }
                        if (desired && !runtimeGranted && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            requestNotificationPermissionIfNeeded()
                            result.success(
                                mapOf(
                                    "ok" to false,
                                    "awaitingPermission" to true,
                                    "granted" to false,
                                    "enabled" to false,
                                    "errorCode" to "permission_required",
                                    "message" to "请在系统弹窗中允许通知权限",
                                ),
                            )
                        } else if (desired && !systemAllowed) {
                            result.success(
                                mapOf(
                                    "ok" to false,
                                    "awaitingPermission" to true,
                                    "granted" to false,
                                    "enabled" to false,
                                    "errorCode" to "system_notifications_disabled",
                                    "message" to "系统设置已关闭本应用通知，请在系统设置中开启",
                                ),
                            )
                        } else {
                            result.success(
                                mapOf(
                                    "ok" to true,
                                    "awaitingPermission" to false,
                                    "granted" to (runtimeGranted && systemAllowed),
                                    "enabled" to (desired && runtimeGranted && systemAllowed),
                                    "errorCode" to "",
                                    "message" to if (desired) "通知权限已就绪" else "已关闭应用通知偏好（前台 VPN 服务通知仍受系统策略约束）",
                                ),
                            )
                        }
                    }
                    "setSpeedNotificationEnabled" -> {
                        val desired = call.argument<Boolean>("enabled") ?: false
                        prefs.edit().putBoolean("speed_notification", desired).apply()
                        VpnRuntimeState.speedNotificationEnabled = desired
                        MeridianVpnService.refreshSpeedNotification(desired)
                        result.success(
                            mapOf(
                                "ok" to true,
                                "enabled" to desired,
                                "errorCode" to "",
                                "message" to if (desired) "已启用通知栏速率刷新" else "已关闭通知栏速率刷新",
                            ),
                        )
                    }
                    "setHideRecentsEnabled" -> {
                        val desired = call.argument<Boolean>("enabled") ?: false
                        prefs.edit().putBoolean("hide_recents", desired).apply()
                        try {
                            applyHideRecentsPreference(desired)
                            result.success(
                                mapOf(
                                    "ok" to true,
                                    "enabled" to desired,
                                    "errorCode" to "",
                                    "message" to if (desired) "已对最近任务隐藏" else "已恢复最近任务可见",
                                ),
                            )
                        } catch (t: Throwable) {
                            result.success(
                                mapOf(
                                    "ok" to false,
                                    "enabled" to !desired,
                                    "errorCode" to "exclude_recents_failed",
                                    "message" to (t.message ?: "更新最近任务可见性失败"),
                                ),
                            )
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, platformIoChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickFile" -> {
                        val mimes = call.argument<List<String>>("mimeTypes") ?: listOf("*/*")
                        pendingPickFileResult?.success(null)
                        pendingPickFileResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = if (mimes.size == 1) mimes.first() else "*/*"
                            if (mimes.size > 1) {
                                putExtra(Intent.EXTRA_MIME_TYPES, mimes.toTypedArray())
                            }
                        }
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, REQ_PICK_FILE)
                        } catch (t: Throwable) {
                            pendingPickFileResult = null
                            result.error("PICKER_UNAVAILABLE", t.message ?: "无法打开系统文件选择器", null)
                        }
                    }
                    "saveFile" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        val suggested = call.argument<String>("suggestedName") ?: "backup.wyj"
                        val mime = call.argument<String>("mimeType") ?: "application/octet-stream"
                        if (bytes == null || bytes.size > MAX_SAF_BYTES) {
                            result.error("FILE_TOO_LARGE", "File bytes null or exceed 24 MiB limit", null)
                            return@setMethodCallHandler
                        }
                        pendingSaveFileResult?.success(null)
                        pendingSaveFileResult = result
                        pendingSaveFileBytes = bytes
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = mime
                            putExtra(Intent.EXTRA_TITLE, sanitizeFileName(suggested))
                        }
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, REQ_SAVE_FILE)
                        } catch (t: Throwable) {
                            pendingSaveFileResult = null
                            pendingSaveFileBytes = null
                            result.error("PICKER_UNAVAILABLE", t.message ?: "无法打开系统保存对话框", null)
                        }
                    }
                    "deleteStagedFile" -> {
                        val path = call.argument<String>("path").orEmpty()
                        ioPool.execute {
                            val deleted = deleteStagedFileSafely(path)
                            mainHandler.post { result.success(deleted) }
                        }
                    }
                    "scanQr" -> {
                        pendingScanQrResult?.success(null)
                        pendingScanQrResult = result
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(Intent(this, QrScannerActivity::class.java), REQ_SCAN_QR)
                        } catch (t: Throwable) {
                            pendingScanQrResult = null
                            result.error("QR_UNAVAILABLE", t.message ?: "无法打开二维码扫描界面", null)
                        }
                    }
                    "encryptSecret" -> {
                        val plaintext = call.argument<String>("plaintext") ?: ""
                        ioPool.execute {
                            try {
                                val sealed = keystoreEncrypt(plaintext.toByteArray(Charsets.UTF_8))
                                mainHandler.post { result.success(sealed) }
                            } catch (t: Throwable) {
                                mainHandler.post {
                                    result.error("KEYSTORE_ENCRYPT_ERROR", t.javaClass.simpleName, null)
                                }
                            }
                        }
                    }
                    "decryptSecret" -> {
                        val ciphertext = call.argument<String>("ciphertext") ?: ""
                        ioPool.execute {
                            try {
                                val plain = keystoreDecrypt(ciphertext)
                                mainHandler.post {
                                    result.success(String(plain, Charsets.UTF_8))
                                }
                            } catch (t: Throwable) {
                                mainHandler.post {
                                    result.error("KEYSTORE_DECRYPT_ERROR", t.javaClass.simpleName, null)
                                }
                            }
                        }
                    }
                    "deleteSecretKey" -> {
                        try {
                            synchronized(CoreRuntime.keystoreLock) {
                                val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
                                if (ks.containsAlias(KEYSTORE_ALIAS)) ks.deleteEntry(KEYSTORE_ALIAS)
                            }
                            result.success(true)
                        } catch (_: Throwable) {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, appUpdateChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getAppInfo" -> ioPool.execute {
                        val info = MeridianUpdateBridge.getAppInfo(applicationContext)
                        mainHandler.post { result.success(info) }
                    }
                    "canRequestPackageInstalls" -> {
                        result.success(MeridianUpdateBridge.canRequestPackageInstalls(applicationContext))
                    }
                    "openUnknownSourcesSettings" -> {
                        result.success(MeridianUpdateBridge.openUnknownSourcesSettings(this))
                    }
                    "verifyApk" -> {
                        val apkPath = call.argument<String>("apkPath").orEmpty()
                        val expectedPkg = call.argument<String>("expectedPackageName").orEmpty()
                        val minVersionCode = (call.argument<Number>("minVersionCode"))?.toLong() ?: 0L
                        val expectedCert = call.argument<String>("expectedCertSha256").orEmpty()
                        val expectedArch = call.argument<String>("expectedArch").orEmpty()
                        ioPool.execute {
                            val res = MeridianUpdateBridge.verifyApk(
                                context = applicationContext,
                                apkPath = apkPath,
                                expectedPackageName = expectedPkg,
                                minVersionCode = minVersionCode,
                                expectedCertSha256 = expectedCert,
                                expectedArch = expectedArch,
                            )
                            mainHandler.post { result.success(res) }
                        }
                    }
                    "installApk" -> {
                        val apkPath = call.argument<String>("apkPath").orEmpty()
                        val expectedSha256 = call.argument<String>("expectedSha256").orEmpty()
                        ioPool.execute {
                            val res = MeridianUpdateBridge.installApk(
                                context = applicationContext,
                                apkPath = apkPath,
                                expectedSha256 = expectedSha256,
                            )
                            mainHandler.post { result.success(res) }
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        handleExternalIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleExternalIntent(intent)
    }

    private fun handleExternalIntent(intent: Intent?) {
        if (intent == null) return
        if ((intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return
        val action = intent.action ?: return
        when (action) {
            ACTION_START_VPN, ACTION_STOP_VPN, ACTION_TOGGLE_VPN -> {
                val token = intent.getStringExtra(EXTRA_INTERNAL_TOKEN)
                // Clear handled action/token so config change or Recents never replays it.
                intent.action = null
                intent.removeExtra(EXTRA_INTERNAL_TOKEN)
                if (!VpnRuntimeState.consumeInternalIntentToken(token)) {
                    emitEvent(
                        mapOf(
                            "type" to "security_warning",
                            "message" to "已拦截未授权的外部控制 Intent: $action",
                        ),
                    )
                    return
                }
                if (eventSink == null) {
                    pendingExternalAction = action
                } else {
                    emitEvent(mapOf("type" to "external_action", "action" to action))
                }
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            REQ_VPN_PREPARE -> {
                pendingVpnPrepareResult?.success(resultCode == Activity.RESULT_OK)
                pendingVpnPrepareResult = null
            }
            REQ_PICK_FILE -> {
                val res = pendingPickFileResult
                pendingPickFileResult = null
                if (res == null) return
                val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
                if (uri == null) {
                    res.success(null)
                    return
                }
                ioPool.execute {
                    val outcome = copySafUriToPrivateStaging(uri)
                    mainHandler.post {
                        if (outcome.errorCode != null) {
                            res.error(outcome.errorCode, outcome.errorMessage, null)
                        } else {
                            res.success(outcome.path)
                        }
                    }
                }
            }
            REQ_SAVE_FILE -> {
                val res = pendingSaveFileResult
                val bytes = pendingSaveFileBytes
                pendingSaveFileResult = null
                pendingSaveFileBytes = null
                if (res == null || bytes == null) return
                val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
                if (uri == null) {
                    res.success(null)
                    return
                }
                ioPool.execute {
                    val ok = writeSafUriBytes(uri, bytes)
                    mainHandler.post {
                        if (ok) {
                            res.success(queryDisplayName(uri))
                        } else {
                            res.error("WRITE_FAILED", "写入目标文件失败", null)
                        }
                    }
                }
            }
            REQ_SCAN_QR -> {
                val res = pendingScanQrResult
                pendingScanQrResult = null
                if (res == null) return
                val qrText = if (resultCode == Activity.RESULT_OK) {
                    data?.getStringExtra(QrScannerActivity.EXTRA_QR_RESULT)
                } else {
                    null
                }
                res.success(qrText)
            }
        }
    }

    private fun sanitizeFileName(raw: String): String {
        val base = raw.substringAfterLast('/').substringAfterLast('\\')
            .replace(Regex("""[^a-zA-Z0-9._\-\u4e00-\u9fff ]"""), "_")
            .trim()
        return if (base.isEmpty() || base == "." || base == "..") "picked_file" else base.take(96)
    }

    private fun queryDisplayName(uri: Uri): String {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            } ?: "selected_file"
        } catch (_: Throwable) {
            "selected_file"
        }
    }

    private data class SafStageOutcome(
        val path: String? = null,
        val errorCode: String? = null,
        val errorMessage: String? = null,
    )

    private fun prunePickedImports() {
        try {
            val stageDir = File(noBackupFilesDir, "picked_imports")
            if (!stageDir.isDirectory) return
            val cutoff = System.currentTimeMillis() - PICKED_IMPORTS_TTL_MS
            stageDir.listFiles()?.forEach { f ->
                if (f.isFile && f.lastModified() < cutoff) {
                    f.delete()
                }
            }
        } catch (_: Throwable) {
        }
    }

    private fun deleteStagedFileSafely(path: String): Boolean {
        return try {
            if (path.isBlank()) return false
            val stageDir = File(noBackupFilesDir, "picked_imports").canonicalFile
            val target = File(path).canonicalFile
            if (target.parentFile != stageDir || !target.isFile) return false
            target.delete()
        } catch (_: Throwable) {
            false
        }
    }

    private fun applyHideRecentsPreference(desired: Boolean) {
        try {
            val am = getSystemService(ActivityManager::class.java)
            val tasks = am?.appTasks ?: emptyList()
            for (task in tasks) {
                task.setExcludeFromRecents(desired)
            }
        } catch (_: Throwable) {
        }
    }

    private fun copySafUriToPrivateStaging(uri: Uri): SafStageOutcome {
        var outFile: File? = null
        return try {
            val stageDir = File(noBackupFilesDir, "picked_imports").apply { mkdirs() }
            val name = sanitizeFileName(queryDisplayName(uri))
            val target = File(stageDir, "${System.currentTimeMillis()}_$name")
            outFile = target
            var total = 0
            val opened = contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(target).use { output ->
                    val buf = ByteArray(16384)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        total += n
                        if (total > MAX_SAF_BYTES) {
                            output.close()
                            target.delete()
                            return SafStageOutcome(
                                errorCode = "FILE_TOO_LARGE",
                                errorMessage = "所选文件超过 24 MiB 限制",
                            )
                        }
                        output.write(buf, 0, n)
                    }
                    output.fd.sync()
                }
                true
            } ?: false
            if (!opened) {
                target.delete()
                return SafStageOutcome(errorCode = "READ_FAILED", errorMessage = "无法打开所选文件")
            }
            if (total <= 0) {
                target.delete()
                return SafStageOutcome(errorCode = "READ_FAILED", errorMessage = "所选文件为空")
            }
            SafStageOutcome(path = target.absolutePath)
        } catch (t: Throwable) {
            outFile?.delete()
            SafStageOutcome(errorCode = "READ_FAILED", errorMessage = t.message ?: "读取所选文件失败")
        }
    }

    private fun writeSafUriBytes(uri: Uri, bytes: ByteArray): Boolean {
        return try {
            contentResolver.openOutputStream(uri, "wt")?.use { out ->
                out.write(bytes)
                out.flush()
            } ?: return false
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun getOrCreateKeystoreKeyLocked(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = ks.getKey(KEYSTORE_ALIAS, null)
        if (existing is SecretKey) return existing
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        val spec = KeyGenParameterSpec.Builder(
            KEYSTORE_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .build()
        gen.init(spec)
        return gen.generateKey()
    }

    private fun keystoreEncrypt(plaintext: ByteArray): String = synchronized(CoreRuntime.keystoreLock) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKeystoreKeyLocked())
        val iv = cipher.iv
        val ct = cipher.doFinal(plaintext)
        val combined = ByteArray(1 + iv.size + ct.size)
        combined[0] = iv.size.toByte()
        System.arraycopy(iv, 0, combined, 1, iv.size)
        System.arraycopy(ct, 0, combined, 1 + iv.size, ct.size)
        Base64.encodeToString(combined, Base64.NO_WRAP)
    }

    private fun keystoreDecrypt(b64: String): ByteArray = synchronized(CoreRuntime.keystoreLock) {
        val combined = Base64.decode(b64, Base64.NO_WRAP)
        require(combined.size > 1 + 12 + 16) { "Ciphertext too short" }
        val ivLen = combined[0].toInt() and 0xFF
        require(ivLen in 12..16 && combined.size > 1 + ivLen + 16) { "Invalid IV length" }
        val iv = combined.copyOfRange(1, 1 + ivLen)
        val ct = combined.copyOfRange(1 + ivLen, combined.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateKeystoreKeyLocked(), GCMParameterSpec(128, iv))
        cipher.doFinal(ct)
    }

    private fun ensureCoreLoaded() {
        CoreRuntime.ensureLoaded(applicationContext)
        if (eventSink != null && myListenerGen == 0L) {
            registerCoreEventListener()
        }
    }

    private fun registerCoreEventListener() {
        val gen = CoreRuntime.activeListenerGen.incrementAndGet()
        myListenerGen = gen
        Core.updateEventListener { bytes ->
            if (CoreRuntime.activeListenerGen.get() == gen) {
                emitEvent(mapOf("type" to "core_event", "payload" to bytes.decodeToString()))
            }
        }
    }

    private fun unregisterCoreEventListenerIfOwned() {
        val gen = myListenerGen
        if (gen != 0L && CoreRuntime.activeListenerGen.compareAndSet(gen, gen + 1L)) {
            if (CoreRuntime.coreLoaded) {
                try {
                    Core.updateEventListener(null)
                } catch (_: Throwable) {
                }
            }
        }
        myListenerGen = 0L
    }

    private fun emitEvent(event: Map<String, Any?>) {
        mainHandler.post {
            eventSink?.success(event)
        }
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                requestPermissions(
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    REQ_NOTIF_PERM,
                )
            }
        }
    }

    private fun queryInstalledApps(includeSystem: Boolean): List<Map<String, Any?>> {
        val pm = packageManager
        val list = mutableListOf<Map<String, Any?>>()
        val apps = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getInstalledApplications(PackageManager.ApplicationInfoFlags.of(0))
        } else {
            @Suppress("DEPRECATION")
            pm.getInstalledApplications(0)
        }
        for (app in apps) {
            val isSystem = (app.flags and ApplicationInfo.FLAG_SYSTEM) != 0
            if (!includeSystem && isSystem) continue
            if (app.packageName == packageName) continue
            val label = try {
                pm.getApplicationLabel(app).toString()
            } catch (_: Throwable) {
                app.packageName
            }
            list.add(
                mapOf(
                    "packageName" to app.packageName,
                    "label" to label,
                    "isSystem" to isSystem,
                ),
            )
        }
        list.sortBy { (it["label"] as? String)?.lowercase().orEmpty() }
        return list
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_NOTIF_PERM) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            emitEvent(
                mapOf(
                    "type" to "device_pref_changed",
                    "key" to "notifications",
                    "granted" to granted,
                ),
            )
        }
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= TRIM_MEMORY_RUNNING_LOW) {
            CoreRuntime.safeForceGC("activity_trim_$level")
        }
    }

    override fun onLowMemory() {
        super.onLowMemory()
        CoreRuntime.safeForceGC("activity_low_memory")
    }

    override fun onDestroy() {
        VpnRuntimeState.removeListener(vpnStateListener)
        eventSink = null
        pendingExternalAction = null
        unregisterCoreEventListenerIfOwned()
        pendingVpnPrepareResult = null
        pendingSaveFileBytes = null
        pendingPickFileResult = null
        pendingSaveFileResult = null
        pendingScanQrResult = null
        super.onDestroy()
    }
}
