package sub.thewyj.uk.meridian

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.File
import java.io.FileNotFoundException

/**
 * Minimal, zero-dependency, read-only ContentProvider granting the Android
 * system package installer temporary access strictly to verified `.apk` files
 * inside `noBackupFilesDir/updates/`.
 *
 * Rejects path traversal, symlinks escaping the updates directory, non-APK
 * extensions, and all write/delete operations.
 */
class UpdateApkProvider : ContentProvider() {
    companion object {
        const val MIME_APK = "application/vnd.android.package-archive"

        fun authorityFor(packageName: String): String = "$packageName.update_provider"

        fun uriFor(packageName: String, apkFile: File): Uri =
            Uri.Builder()
                .scheme("content")
                .authority(authorityFor(packageName))
                .appendPath("updates")
                .appendPath(apkFile.name)
                .build()
    }

    override fun onCreate(): Boolean = true

    private fun resolveSafeApk(uri: Uri): File {
        val ctx = context ?: throw FileNotFoundException("Context unavailable")
        val segments = uri.pathSegments
        if (segments.size != 2 || segments[0] != "updates") {
            throw SecurityException("Disallowed update URI path")
        }
        val fileName = segments[1]
        if (fileName.isEmpty() ||
            fileName.contains('/') ||
            fileName.contains('\\') ||
            fileName.contains("..") ||
            !fileName.lowercase().endsWith(".apk")
        ) {
            throw SecurityException("Disallowed update file name")
        }
        val baseDir = File(ctx.noBackupFilesDir, "updates").canonicalFile
        val target = File(baseDir, fileName).canonicalFile
        if (target.parentFile != baseDir || !target.isFile) {
            throw FileNotFoundException("APK not found in update staging directory")
        }
        return target
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") {
            throw SecurityException("Read-only provider")
        }
        val apk = resolveSafeApk(uri)
        return ParcelFileDescriptor.open(apk, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun getType(uri: Uri): String = MIME_APK

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor {
        val apk = resolveSafeApk(uri)
        val cols = projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        val cursor = MatrixCursor(cols, 1)
        val row = cols.map { col ->
            when (col) {
                OpenableColumns.DISPLAY_NAME -> apk.name
                OpenableColumns.SIZE -> apk.length()
                else -> null
            }
        }
        cursor.addRow(row)
        return cursor
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? =
        throw UnsupportedOperationException("Read-only provider")

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException("Read-only provider")

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = throw UnsupportedOperationException("Read-only provider")
}
