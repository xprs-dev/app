package com.xprs.app

import android.os.Handler
import android.os.Looper
import android.os.Process
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.FileInputStream
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * SHA-256 of files on disk, for a collection made from a folder
 * (lib/services/files/file_hash.dart, CoreHost.hashFiles).
 *
 *   sha256 {paths} -> [hex or null, ...] in the same order
 *
 * MessageDigest is BoringSSL (Conscrypt), which hashes in the ARMv8 crypto
 * instructions: Dart's own SHA-256 cost a Hotwav 12% of its battery an hour
 * reading a folder (2026-12-08). One background thread at background
 * priority, so a group waits behind the one before it and the UI never
 * does; the answer goes back on the main thread, as a channel requires.
 */
object FileHashBridge {
    private const val CHANNEL = "com.xprs.app/files"

    private var channel: MethodChannel? = null
    private var engine: FlutterEngine? = null
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
            r.run()
        }, "xprs-file-hash")
    }
    private val buf = ByteArray(1 shl 20)

    @Synchronized
    fun attach(flutterEngine: FlutterEngine) {
        if (engine === flutterEngine && channel != null) return
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .also { ch -> ch.setMethodCallHandler { call, result -> handle(call, result) } }
        engine = flutterEngine
    }

    @Synchronized
    fun dispose(flutterEngine: FlutterEngine) {
        if (engine !== flutterEngine) return
        channel?.setMethodCallHandler(null)
        channel = null
        engine = null
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "sha256") {
            result.notImplemented()
            return
        }
        val paths = call.argument<List<String>>("paths") ?: emptyList()
        worker.execute {
            val out = paths.map { hash(it) }
            main.post { result.success(out) }
        }
    }

    /** The hex SHA-256 of the file at [path], null when it cannot be read. */
    private fun hash(path: String): String? = try {
        val md = MessageDigest.getInstance("SHA-256")
        FileInputStream(path).use { s ->
            while (true) {
                val n = s.read(buf)
                if (n < 0) break
                md.update(buf, 0, n)
            }
        }
        md.digest().joinToString("") { "%02x".format(it) }
    } catch (e: Exception) {
        null
    }
}
