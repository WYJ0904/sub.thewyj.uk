package sub.thewyj.uk.meridian

import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.net.Uri
import android.os.Build
import android.provider.Settings
import java.io.File
import java.security.MessageDigest
import java.util.zip.ZipFile

/**
 * Native Android in-app update verifier and system installer bridge.
 *
 * Strictly verifies package name, monotonic versionCode (no downgrades or
 * same-version reinstalls), exact signing certificate SHA-256 match against
 * the installed app (or manifest override), and ABI compatibility before
 * handing off to Android's standard package installer via [UpdateApkProvider].
 *
 * Never attempts silent/root installs or bypasses system permission prompts.
 */
object MeridianUpdateBridge {
    private const val MIME_APK = UpdateApkProvider.MIME_APK

    fun getAppInfo(context: Context): Map<String, Any?> {
        val pm = context.packageManager
        val pkgInfo = getInstalledPackageInfo(pm, context.packageName)
        val versionCode = extractVersionCode(pkgInfo)
        val certSet = extractCertSha256Set(pkgInfo)
        val certSha = certSet.firstOrNull().orEmpty()
        val updatesDir = File(context.noBackupFilesDir, "updates").apply { mkdirs() }
        return mapOf(
            "packageName" to context.packageName,
            "versionName" to (pkgInfo.versionName ?: ""),
            "versionCode" to versionCode,
            "sdkInt" to Build.VERSION.SDK_INT,
            "abis" to Build.SUPPORTED_ABIS.toList(),
            "signingCertSha256" to certSha,
            "noBackupUpdatesDir" to updatesDir.absolutePath,
        )
    }

    fun canRequestPackageInstalls(context: Context): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            context.packageManager.canRequestPackageInstalls()
        } else {
            true
        }
    }

    fun openUnknownSourcesSettings(context: Context): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val intent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${context.packageName}"),
                ).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(intent)
                true
            } else {
                false
            }
        } catch (_: Throwable) {
            false
        }
    }

    fun verifyApk(
        context: Context,
        apkPath: String,
        expectedPackageName: String,
        minVersionCode: Long,
        expectedCertSha256: String,
        expectedArch: String,
    ): Map<String, Any?> {
        return try {
            val baseDir = File(context.noBackupFilesDir, "updates").canonicalFile
            val apkFile = File(apkPath).canonicalFile
            if (apkFile.parentFile != baseDir || !apkFile.isFile) {
                return fail("assetNotFound", "安装包不在受信任的更新暂存目录内")
            }

            val pm = context.packageManager
            val installedInfo = getInstalledPackageInfo(pm, context.packageName)
            val installedCertSet = extractCertSha256Set(installedInfo)
            val targetPkg = expectedPackageName.ifBlank { context.packageName }

            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                PackageManager.GET_SIGNING_CERTIFICATES
            } else {
                @Suppress("DEPRECATION")
                PackageManager.GET_SIGNATURES
            }
            val archiveInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getPackageArchiveInfo(
                    apkFile.absolutePath,
                    PackageManager.PackageInfoFlags.of(flags.toLong()),
                )
            } else {
                @Suppress("DEPRECATION")
                pm.getPackageArchiveInfo(apkFile.absolutePath, flags)
            } ?: return fail("invalidResponse", "无法解析 APK 包信息（文件可能已损坏）")

            if (archiveInfo.packageName != context.packageName || archiveInfo.packageName != targetPkg) {
                return fail(
                    "apkPackageMismatch",
                    "APK 包名不匹配（预期 ${context.packageName}，实际 ${archiveInfo.packageName}）",
                )
            }

            val archiveVersionCode = extractVersionCode(archiveInfo)
            val installedVersionCode = extractVersionCode(installedInfo)
            val requiredMin = maxOf(minVersionCode, installedVersionCode + 1)
            if (archiveVersionCode < requiredMin) {
                return fail(
                    "apkVersionRejected",
                    "拒绝降级或同版本覆盖（当前 $installedVersionCode，目标 $archiveVersionCode）",
                )
            }

            val archiveCertSet = extractCertSha256Set(archiveInfo)
            if (archiveCertSet.isEmpty() || installedCertSet.isEmpty()) {
                return fail(
                    "apkSignatureMismatch",
                    "APK 缺少有效签名证书，已拒绝安装",
                )
            }
            if (archiveCertSet != installedCertSet) {
                return fail(
                    "apkSignatureMismatch",
                    "APK 签名证书集合与已安装应用不一致，无法覆盖升级",
                )
            }
            val requiredCert = expectedCertSha256.trim().lowercase()
            if (requiredCert.isNotEmpty() && (archiveCertSet.size != 1 || archiveCertSet.first() != requiredCert)) {
                return fail(
                    "apkSignatureMismatch",
                    "APK 签名证书与预期发行签名不一致，已拒绝安装",
                )
            }
            val archiveCertSha = archiveCertSet.first()

            if (expectedArch.isNotBlank() && !apkSupportsAbi(apkFile, expectedArch)) {
                return fail(
                    "apkAbiMismatch",
                    "APK 不包含当前设备架构 ($expectedArch) 所需的原生库",
                )
            }

            mapOf(
                "ok" to true,
                "errorCode" to "none",
                "message" to "APK 校验通过",
                "packageName" to archiveInfo.packageName,
                "versionCode" to archiveVersionCode,
                "versionName" to (archiveInfo.versionName ?: ""),
                "signingCertSha256" to archiveCertSha,
            )
        } catch (t: Throwable) {
            fail("installLaunchFailed", "APK 校验异常：${t.javaClass.simpleName}")
        }
    }

    fun installApk(
        context: Context,
        apkPath: String,
        expectedSha256: String = "",
    ): Map<String, Any?> {
        return try {
            if (!canRequestPackageInstalls(context)) {
                return fail("permissionDenied", "缺少“安装未知应用”权限")
            }
            val installedInfo = getInstalledPackageInfo(context.packageManager, context.packageName)
            val installedVersionCode = extractVersionCode(installedInfo)
            val primaryAbi = Build.SUPPORTED_ABIS.firstOrNull {
                it == "arm64-v8a" || it == "x86_64"
            } ?: Build.SUPPORTED_ABIS.firstOrNull().orEmpty()

            val recheck = verifyApk(
                context = context,
                apkPath = apkPath,
                expectedPackageName = context.packageName,
                minVersionCode = installedVersionCode + 1,
                expectedCertSha256 = "",
                expectedArch = primaryAbi,
            )
            if (recheck["ok"] != true) {
                return recheck
            }

            val apkFile = File(apkPath).canonicalFile
            val normalizedExpectedSha = expectedSha256.trim().lowercase()
            if (normalizedExpectedSha.isNotEmpty()) {
                val actualSha = computeFileSha256(apkFile)
                if (actualSha != normalizedExpectedSha) {
                    return fail("hashMismatch", "安装包 SHA-256 复核失败，文件可能已被篡改")
                }
            }

            val uri = UpdateApkProvider.uriFor(context.packageName, apkFile)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, MIME_APK)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            mapOf(
                "ok" to true,
                "errorCode" to "none",
                "message" to "已调起系统安装器，请按提示完成覆盖升级",
            )
        } catch (t: Throwable) {
            fail("installLaunchFailed", "调起系统安装器失败：${t.javaClass.simpleName}")
        }
    }

    private fun computeFileSha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(16384)
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                digest.update(buf, 0, n)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun apkSupportsAbi(apkFile: File, expectedArch: String): Boolean {
        return try {
            ZipFile(apkFile).use { zip ->
                val requiredCoreEntry = "lib/${expectedArch.lowercase()}/libclash.so"
                var hasAnyNative = false
                var hasRequiredCore = false
                val entries = zip.entries()
                while (entries.hasMoreElements()) {
                    val name = entries.nextElement().name.lowercase()
                    if (name.startsWith("lib/") && name.endsWith(".so")) {
                        hasAnyNative = true
                        if (name == requiredCoreEntry) {
                            hasRequiredCore = true
                            break
                        }
                    }
                }
                hasAnyNative && hasRequiredCore
            }
        } catch (_: Throwable) {
            false
        }
    }

    private fun getInstalledPackageInfo(pm: PackageManager, pkg: String): PackageInfo {
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            @Suppress("DEPRECATION")
            PackageManager.GET_SIGNATURES
        }
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getPackageInfo(pkg, PackageManager.PackageInfoFlags.of(flags.toLong()))
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(pkg, flags)
        }
    }

    private fun extractVersionCode(info: PackageInfo): Long {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
    }

    private fun extractCertSha256Set(info: PackageInfo): Set<String> {
        val sigs: List<Signature> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val signingInfo = info.signingInfo ?: return emptySet()
            if (signingInfo.hasMultipleSigners()) {
                signingInfo.apkContentsSigners?.toList().orEmpty()
            } else {
                listOfNotNull(signingInfo.signingCertificateHistory?.lastOrNull())
            }
        } else {
            @Suppress("DEPRECATION")
            info.signatures?.toList().orEmpty()
        }
        if (sigs.isEmpty()) return emptySet()
        return sigs.mapTo(sortedSetOf()) { sig ->
            val digest = MessageDigest.getInstance("SHA-256").digest(sig.toByteArray())
            digest.joinToString("") { "%02x".format(it) }
        }
    }

    private fun fail(code: String, message: String): Map<String, Any?> = mapOf(
        "ok" to false,
        "errorCode" to code,
        "message" to message,
    )
}
