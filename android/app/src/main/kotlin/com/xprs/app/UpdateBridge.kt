package com.xprs.app

import android.app.DownloadManager
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.Environment
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * The half of the Update Center channel that needs nothing but a [Context].
 *
 * This exists because an always-on station never opens its UI. The channel used
 * to be registered only in MainActivity.configureFlutterEngine, so on a
 * headless engine (BootReceiver -> BgService -> ensureFlutterEngine) it did not
 * exist at all: every call threw MissingPluginException, Dart swallowed it and
 * returned null, and the update mirror downloaded nothing forever without one
 * line of complaint.
 *
 * So the download methods live here, attached per engine by
 * [NativeBridgeRegistry] exactly like BLE and WiFi Direct. The calls that
 * genuinely need a foreground Activity -- installing an APK, opening a settings
 * screen -- stay in MainActivity and reach us through [uiHandler], which is set
 * while an Activity is attached and null the rest of the time. One channel with
 * one handler: registering a second MethodChannel under the same name would
 * silently replace the first, and which one won would depend on attach order.
 */
object UpdateBridge {
    private const val TAG = "UpdateBridge"
    const val CHANNEL = "com.xprs.app/updates"

    /**
     * Set by MainActivity while it is attached. Returns true when it handled the
     * call. Null on a headless engine, where those methods are unreachable by
     * definition -- the mirror never installs anything.
     */
    @Volatile
    var uiHandler: ((MethodCall, MethodChannel.Result) -> Boolean)? = null

    private var channel: MethodChannel? = null
    private var engine: FlutterEngine? = null

    @Synchronized
    fun attach(context: Context, flutterEngine: FlutterEngine) {
        if (engine === flutterEngine && channel != null) return
        val app = context.applicationContext
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .also { ch -> ch.setMethodCallHandler { call, result -> handle(app, call, result) } }
        engine = flutterEngine
        Log.d(TAG, "update bridge attached")
    }

    @Synchronized
    fun dispose(flutterEngine: FlutterEngine) {
        if (engine !== flutterEngine) return
        channel?.setMethodCallHandler(null)
        channel = null
        engine = null
    }

    private fun handle(app: Context, call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getSupportedAbis" ->
                result.success(android.os.Build.SUPPORTED_ABIS.toList())
            "getCurrentApkPath" -> result.success(app.applicationInfo.sourceDir)
            "installerPackage" -> result.success(installerPackage(app))
            // An APK learned from an archive alone (no web feed named its
            // digest): installed only when it is this app, signed with the
            // key the running app carries.
            "apkSameSigner" -> {
                val path = call.argument<String>("path")
                result.success(path != null && apkSameSigner(app, path))
            }
            "openFdroid" -> result.success(openFdroid(app))
            // System DownloadManager: a process-independent download that survives
            // the app being closed, auto-resumes an interrupted transfer, and only
            // reports success once the whole file has landed (so we never hand a
            // truncated APK to the installer or to the folder differ). The bytes go
            // straight to disk and never enter the Dart heap.
            "enqueueDownload" -> {
                val url = call.argument<String>("url")
                val name = call.argument<String>("filename")
                if (url == null || name == null) {
                    result.error("ARG", "url and filename required", null)
                } else {
                    val title = call.argument<String>("title") ?: "XPRS update"
                    val overMetered = call.argument<Boolean>("overMetered") ?: true
                    result.success(enqueueDownload(app, url, name, title, overMetered))
                }
            }
            "queryDownload" -> {
                val id = (call.argument<Number>("id"))?.toLong()
                if (id == null) result.error("ARG", "id required", null)
                else result.success(queryDownload(app, id))
            }
            "isMetered" -> result.success(isMetered(app))
            "removeDownload" -> {
                val id = (call.argument<Number>("id"))?.toLong()
                if (id != null) removeDownload(app, id)
                result.success(true)
            }
            else -> {
                val ui = uiHandler
                if (ui == null || !ui(call, result)) {
                    // Headless: no Activity to install from or show settings on.
                    result.error(
                        "NO_UI",
                        "${call.method} needs a foreground Activity",
                        null,
                    )
                }
            }
        }
    }

    private fun dm(ctx: Context): DownloadManager =
        ctx.getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager

    /**
     * Enqueue a background download into the app's external files dir (no storage
     * permission needed, and readable by the FileProvider for install). Returns the
     * DownloadManager id, or -1 on failure. Cleans any stale file of the same name
     * first so a fresh enqueue doesn't collide with a partial from a prior run.
     */
    private fun enqueueDownload(
        ctx: Context,
        url: String,
        filename: String,
        title: String,
        overMetered: Boolean,
    ): Long {
        return try {
            val dir = ctx.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
            File(dir, filename).takeIf { it.exists() }?.delete()
            val req = DownloadManager.Request(Uri.parse(url))
                .setTitle(title)
                .setDescription(filename)
                // Progress only: the app posts its own "ready to install"
                // once the file is verified, and tapping that opens Updates.
                .setNotificationVisibility(
                    DownloadManager.Request.VISIBILITY_VISIBLE,
                )
                .setDestinationInExternalFilesDir(
                    ctx, Environment.DIRECTORY_DOWNLOADS, filename,
                )
                // False for an automatic download unless the user allowed
                // mobile data: the job then waits for Wi-Fi by itself.
                .setAllowedOverMetered(overMetered)
                .setAllowedOverRoaming(overMetered)
                .addRequestHeader("User-Agent", "xprs-updater")
            dm(ctx).enqueue(req)
        } catch (e: Exception) {
            Log.e(TAG, "enqueueDownload failed: ${e.message}")
            -1L
        }
    }

    /** Whether the active network is metered (mobile data). */
    private fun isMetered(ctx: Context): Boolean = try {
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE)
            as android.net.ConnectivityManager
        cm.isActiveNetworkMetered
    } catch (e: Exception) {
        false
    }

    /**
     * Poll a DownloadManager job. Returns a map Dart reads:
     *   status: "pending"|"running"|"paused"|"success"|"failed"|"unknown"
     *   downloaded/total: bytes (total is -1 until the server sends Content-Length)
     *   localPath: absolute file path once successful, else null
     *   reason: the numeric failure/paused reason (0 when not applicable)
     */
    private fun queryDownload(ctx: Context, id: Long): Map<String, Any?> {
        var cursor: Cursor? = null
        return try {
            cursor = dm(ctx).query(DownloadManager.Query().setFilterById(id))
            if (cursor == null || !cursor.moveToFirst()) {
                return mapOf("status" to "unknown")
            }
            fun col(name: String) = cursor.getColumnIndex(name)
            val statusCode = cursor.getInt(col(DownloadManager.COLUMN_STATUS))
            val downloaded =
                cursor.getLong(col(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR))
            val total = cursor.getLong(col(DownloadManager.COLUMN_TOTAL_SIZE_BYTES))
            val reason = cursor.getInt(col(DownloadManager.COLUMN_REASON))
            var localPath: String? = null
            if (statusCode == DownloadManager.STATUS_SUCCESSFUL) {
                val localUri = cursor.getString(col(DownloadManager.COLUMN_LOCAL_URI))
                if (localUri != null) localPath = Uri.parse(localUri).path
            }
            val status = when (statusCode) {
                DownloadManager.STATUS_PENDING -> "pending"
                DownloadManager.STATUS_RUNNING -> "running"
                DownloadManager.STATUS_PAUSED -> "paused"
                DownloadManager.STATUS_SUCCESSFUL -> "success"
                DownloadManager.STATUS_FAILED -> "failed"
                else -> "unknown"
            }
            mapOf(
                "status" to status,
                "downloaded" to downloaded,
                "total" to total,
                "localPath" to localPath,
                "reason" to reason,
            )
        } catch (e: Exception) {
            mapOf("status" to "unknown")
        } finally {
            cursor?.close()
        }
    }

    private fun removeDownload(ctx: Context, id: Long) {
        try {
            dm(ctx).remove(id)
        } catch (_: Exception) {
        }
    }

    /**
     * F-Droid clients, most likely first. Each must also be listed under
     * <queries> in the manifest, or Android 11+ hides it from us.
     */
    private val FDROID_CLIENTS = listOf(
        "org.fdroid.fdroid",
        "org.fdroid.basic",
        "com.looker.droidify",
        "com.machiav3lli.fdroid",
    )

    /** SHA-256 of each current signing certificate of [info]. */
    @Suppress("DEPRECATION")
    private fun signerDigests(info: android.content.pm.PackageInfo?): Set<String> {
        if (info == null) return emptySet()
        val sigs = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners ?: info.signatures
        } else {
            info.signatures
        } ?: return emptySet()
        val md = java.security.MessageDigest.getInstance("SHA-256")
        return sigs.map { s -> md.digest(s.toByteArray()).joinToString("") { "%02x".format(it) } }.toSet()
    }

    /** Whether the APK at [path] is this app, signed by the same key. */
    @Suppress("DEPRECATION")
    private fun apkSameSigner(ctx: Context, path: String): Boolean = try {
        val pm = ctx.packageManager
        val flags = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.P) {
            android.content.pm.PackageManager.GET_SIGNING_CERTIFICATES or
                android.content.pm.PackageManager.GET_SIGNATURES
        } else {
            android.content.pm.PackageManager.GET_SIGNATURES
        }
        val apk = pm.getPackageArchiveInfo(path, flags)
        val own = pm.getPackageInfo(ctx.packageName, flags)
        val theirs = signerDigests(apk)
        apk != null && apk.packageName == ctx.packageName &&
            theirs.isNotEmpty() && theirs == signerDigests(own)
    } catch (e: Exception) {
        Log.w("UpdateBridge", "apkSameSigner: $e")
        false
    }

    /** The package that installed (or last updated) this app, or null. */
    private fun installerPackage(ctx: Context): String? = try {
        val pm = ctx.packageManager
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.R) {
            pm.getInstallSourceInfo(ctx.packageName).installingPackageName
        } else {
            @Suppress("DEPRECATION")
            pm.getInstallerPackageName(ctx.packageName)
        }
    } catch (e: Exception) {
        null
    }

    /**
     * Show this app in an F-Droid client, which then offers the update. The
     * client that installed us goes first. Falls back to the F-Droid web page
     * when no client is installed. Returns the package opened, "web", or null.
     */
    private fun openFdroid(ctx: Context): String? {
        val installer = installerPackage(ctx)
        val order = FDROID_CLIENTS.sortedBy { if (it == installer) 0 else 1 }
        val details = Uri.parse("market://details?id=${ctx.packageName}")
        for (pkg in order) {
            val intent = android.content.Intent(android.content.Intent.ACTION_VIEW, details)
                .setPackage(pkg)
                .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
            if (intent.resolveActivity(ctx.packageManager) == null) continue
            try {
                ctx.startActivity(intent)
                return pkg
            } catch (e: Exception) {
                Log.w(TAG, "openFdroid: $pkg refused: ${e.message}")
            }
        }
        return try {
            ctx.startActivity(
                android.content.Intent(
                    android.content.Intent.ACTION_VIEW,
                    Uri.parse("https://f-droid.org/packages/${ctx.packageName}/"),
                ).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            "web"
        } catch (e: Exception) {
            Log.w(TAG, "openFdroid: no browser either: ${e.message}")
            null
        }
    }
}
