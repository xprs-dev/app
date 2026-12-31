package com.xprs.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Shared wiring for the `bg_service` method channel and for posting user-visible
 * event notifications.
 *
 * The same channel logic is used whether the Flutter engine was created by the
 * Activity (normal launch) or headlessly by [XprsApplication] at boot, so the
 * background service behaves identically in both cases. The resulting channel is
 * published on [XprsApplication.bgChannel] so [BgService] can drive `onTick`
 * (and any other native -> Dart pings) without needing an Activity.
 */
object BgBridge {
    private const val TAG = "BgBridge"
    const val CHANNEL_NAME = "com.xprs.app/bg_service"
    private const val EVENT_CHANNEL_ID = "aurora_events"
    const val PREFS_NAME = "FlutterSharedPreferences"
    const val AUTO_START_KEY = "flutter.autoStartOnBoot"

    /**
     * Attach the bg_service channel + handler to [engine] and publish it for the
     * service. Idempotent — safe to call again when the Activity reuses a
     * pre-warmed engine.
     */
    fun attach(context: Context, engine: FlutterEngine) {
        val appCtx = context.applicationContext
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME)
        hearActs(appCtx, ch)
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                // Dart reached its first runApp on this engine, so a view may be
                // attached to it. Sent by every engine, headless or not.
                "dartReady" -> {
                    XprsApplication.dartReady = true
                    result.success(true)
                }
                // The API level, so Dart can tell which runtime permissions this
                // OS actually has. dart:io only reports the kernel version.
                "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                "start" -> {
                    val text = call.argument<String>("text") ?: "Running in background"
                    val i = Intent(appCtx, BgService::class.java).putExtra("text", text)
                    // Android 12+ refuses a foreground start from the
                    // background, and an OEM can refuse it for its own
                    // reasons: the app then runs without the service rather
                    // than crashing on the platform thread.
                    try {
                        ContextCompat.startForegroundService(appCtx, i)
                        result.success(true)
                    } catch (e: Throwable) {
                        Log.w(TAG, "foreground service refused: ${e.message}")
                        result.success(false)
                    }
                }
                // The notification text changed (profile, stations in reach):
                // redraw it in place. Re-sending "start" would re-run the
                // whole foreground start on every change.
                "text" -> {
                    BgService.setText(
                        call.argument<String>("text") ?: "",
                        call.argument<Int>("progress") ?: -1,
                    )
                    result.success(true)
                }
                // Dart's PowerState published a new tier: heartbeat period,
                // wake-lock policy and WiFi-lock strength follow it. Delivery
                // does not — the scan, the service and the multicast lock are
                // untouched by this.
                "power.tier" -> {
                    BgService.setTier(call.argument<String>("tier") ?: "active")
                    result.success(true)
                }
                "stop" -> {
                    appCtx.stopService(Intent(appCtx, BgService::class.java))
                    result.success(true)
                }
                // Before this process ends itself: answered when it is off.
                "radio.off" -> NativeBridgeRegistry.radioOff { result.success(true) }
                // Profile change: this process ends and the app opens again.
                "restart" -> {
                    try {
                        RestartActivity.restart(appCtx)
                        result.success(true)
                    } catch (e: Throwable) {
                        Log.w(TAG, "restart refused: ${e.message}")
                        result.success(false)
                    }
                }
                "notify" -> {
                    val id = call.argument<Int>("id") ?: (System.currentTimeMillis() and 0x7fffffff).toInt()
                    val title = call.argument<String>("title") ?: "XPRS"
                    val body = call.argument<String>("body")
                    notify(
                        appCtx, id, title, body,
                        wapp = call.argument<String>("wapp"),
                        convo = call.argument<String>("convo"),
                        view = call.argument<String>("view"),
                        n = call.argument<String>("n"),
                        picture = call.argument<ByteArray>("picture"),
                        acts = call.argument<List<String>>("acts") ?: emptyList(),
                        actLabels = call.argument<List<String>>("actLabels") ?: emptyList(),
                    )
                    result.success(true)
                }
                // The user read their notifications in-app (notification center
                // opened / cleared): the shade must agree. Cancels every event
                // notification this process posted; the ongoing foreground-
                // service and media notifications are untouched.
                "notify_clear" -> {
                    clearEvents(appCtx)
                    result.success(true)
                }
                // The person has been shown what some notifications were
                // about (NotificationService.markSeen): withdraw exactly those.
                "notify_seen" -> {
                    // One notification by its identity (opened or resolved
                    // in-app), rather than everything about a target.
                    val n = call.argument<String>("n")
                    if (!n.isNullOrEmpty()) withdrawById(appCtx, n)
                    else withdraw(
                        appCtx,
                        wapp = call.argument<String>("wapp") ?: "",
                        convo = call.argument<String>("convo"),
                        view = call.argument<String>("view"),
                        all = call.argument<Boolean>("all") ?: false,
                    )
                    result.success(true)
                }
                "media.update" -> {
                    MediaController.update(
                        appCtx,
                        state = call.argument<String>("state") ?: "playing",
                        title = call.argument<String>("title") ?: "",
                        artist = call.argument<String>("artist") ?: "",
                        durationMs = (call.argument<Number>("durationMs") ?: 0).toLong(),
                        positionMs = (call.argument<Number>("positionMs") ?: 0).toLong(),
                        canNext = call.argument<Boolean>("canNext") ?: false,
                        canPrev = call.argument<Boolean>("canPrev") ?: false,
                    )
                    result.success(true)
                }
                "media.stop" -> {
                    MediaController.stop(appCtx)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        XprsApplication.bgChannel = ch
        Log.d(TAG, "bg_service channel attached")
    }

    /** Ids of event notifications posted by this process, so notify_clear can
     * cancel exactly them (never the foreground-service / media entries). */
    private val postedEventIds = mutableSetOf<Int>()

    /** Cancel every event notification we posted — the in-app notification
     * center was read, and a shade that still shows them is lying. Also sweeps
     * the whole event id range (9000..9099, see platform_io._androidNotifId):
     * a previous process (headless boot) may have posted entries this process
     * never saw. Service/media notifications live at 7001/7002 — untouched. */
    fun clearEvents(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        synchronized(postedEventIds) { postedEventIds.clear() }
        // Event notifications are posted with a TAG (what they are about), and
        // a tagged one is only cancelled by its tag and id together.
        for (sbn in nm.activeNotifications) {
            if (sbn.id in 9000..9099) nm.cancel(sbn.tag, sbn.id)
        }
        for (id in 9000..9099) nm.cancel(id)
    }

    /** What an event notification is about, as its tag:
     * `xprs` | wapp | convo | view. Read back from the shade itself, so a
     * notification posted by a previous process (headless from boot) can be
     * withdrawn by this one, which never knew its id. */
    private const val TAG_SEP = "\u0001"
    private fun aboutTag(wapp: String?, convo: String?, view: String?) =
        listOf("xprs", wapp ?: "", convo ?: "", view ?: "").joinToString(TAG_SEP)

    /** Withdraw the event notifications about one target. The rule is the
     * Dart side's (NotificationService.markSeen): same wapp, and then the same
     * conversation, or the same view, or (for a target-less ask) only the
     * notifications that named no target at all. */
    fun withdraw(
        context: Context, wapp: String, convo: String?, view: String?, all: Boolean = false,
    ) {
        if (wapp.isEmpty()) return
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        for (sbn in nm.activeNotifications) {
            val parts = (sbn.tag ?: continue).split(TAG_SEP)
            if (parts.size != 4 || parts[0] != "xprs" || parts[1] != wapp) continue
            val nConvo = parts[2]
            val nView = parts[3]
            val about = when {
                all -> true // a screen listing all of this wapp's notifications
                nConvo.isNotEmpty() -> nConvo == (convo ?: "")
                nView.isNotEmpty() -> nView == (view ?: "")
                else -> true // about the wapp itself: seen once it is open
            }
            if (about) nm.cancel(sbn.tag, sbn.id)
        }
    }

    /** The extras key under which an event notification carries its XPRS
     * identity (NotificationService.idOf), read back by [withdrawById]. */
    private const val EXTRA_N = "xprs_n"

    /** Withdraw the one event notification whose identity is [n]. */
    fun withdrawById(context: Context, n: String) {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        for (sbn in nm.activeNotifications) {
            if (sbn.id !in 9000..9099) continue
            if (sbn.notification.extras?.getString(EXTRA_N) == n) nm.cancel(sbn.tag, sbn.id)
        }
    }

    private const val ACTION_ACT = "com.xprs.app.NOTIFICATION_ACT"
    private const val EXTRA_ACT = "act"
    private var actReceiver: android.content.BroadcastReceiver? = null

    /** A button of a notification was pressed: Dart, which raised it, is told.
     * The process is alive while such a question is open (the foreground
     * service), so nothing is declared in the manifest. */
    private fun hearActs(context: Context, ch: MethodChannel) {
        actReceiver?.let { runCatching { context.unregisterReceiver(it) } }
        val r = object : android.content.BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                val n = i.getStringExtra(EXTRA_N) ?: return
                withdrawById(c, n)
                ch.invokeMethod("notify.act", mapOf("n" to n, "act" to i.getStringExtra(EXTRA_ACT)))
            }
        }
        actReceiver = r
        ContextCompat.registerReceiver(
            context, r, android.content.IntentFilter(ACTION_ACT), ContextCompat.RECEIVER_NOT_EXPORTED,
        )
    }

    /** Post a heads-up notification for a message/event. Tapping opens the
     * app — and when [wapp] is given, deep-links straight to that wapp (and
     * to [convo] or [view] inside it) via xprs://open, the same route the in-app
     * notification center takes. A notification that names a conversation
     * must open that conversation, not a front page. */
    /// The sender's picture as a round icon of at most 192 px, or null when
    /// there is none or it does not decode.
    private fun roundIcon(bytes: ByteArray?): android.graphics.Bitmap? {
        if (bytes == null || bytes.isEmpty()) return null
        return try {
            val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
            android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            var sample = 1
            while (bounds.outWidth / (sample * 2) >= 192 && bounds.outHeight / (sample * 2) >= 192) sample *= 2
            val src = android.graphics.BitmapFactory.decodeByteArray(
                bytes, 0, bytes.size,
                android.graphics.BitmapFactory.Options().apply { inSampleSize = sample },
            ) ?: return null
            val side = minOf(src.width, src.height, 192)
            val square = android.graphics.Bitmap.createScaledBitmap(
                android.graphics.Bitmap.createBitmap(
                    src, (src.width - minOf(src.width, src.height)) / 2,
                    (src.height - minOf(src.width, src.height)) / 2,
                    minOf(src.width, src.height), minOf(src.width, src.height),
                ),
                side, side, true,
            )
            val out = android.graphics.Bitmap.createBitmap(side, side, android.graphics.Bitmap.Config.ARGB_8888)
            val canvas = android.graphics.Canvas(out)
            val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                shader = android.graphics.BitmapShader(
                    square, android.graphics.Shader.TileMode.CLAMP, android.graphics.Shader.TileMode.CLAMP,
                )
            }
            canvas.drawCircle(side / 2f, side / 2f, side / 2f, paint)
            out
        } catch (_: Throwable) {
            null
        }
    }

    fun notify(
        context: Context,
        id: Int,
        title: String,
        body: String?,
        wapp: String? = null,
        convo: String? = null,
        view: String? = null,
        n: String? = null,
        picture: ByteArray? = null,
        acts: List<String> = emptyList(),
        actLabels: List<String> = emptyList(),
    ) {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            nm.getNotificationChannel(EVENT_CHANNEL_ID) == null
        ) {
            val channel = NotificationChannel(
                EVENT_CHANNEL_ID,
                "Messages & events",
                NotificationManager.IMPORTANCE_HIGH,
            ).apply { description = "New messages and events from background wapps" }
            nm.createNotificationChannel(channel)
        }
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
        if (launch != null && !wapp.isNullOrEmpty()) {
            val uri = android.net.Uri.Builder()
                .scheme("xprs").authority("open")
                .appendQueryParameter("wapp", wapp)
                .apply { if (!convo.isNullOrEmpty()) appendQueryParameter("convo", convo) }
                // A wapp whose tap target is not a conversation says which
                // view to open instead — Social's is the thread the reply is
                // in, and without it the tap lands on the feed and the person
                // has to go looking for what they were just told about.
                .apply { if (!view.isNullOrEmpty()) appendQueryParameter("view", view) }
                // Which notification this is, so the tap marks exactly this
                // one read in the app (DeepLinkService -> openNotificationTarget).
                .apply { if (!n.isNullOrEmpty()) appendQueryParameter("n", n) }
                .build()
            launch.action = Intent.ACTION_VIEW
            launch.data = uri
        }
        val pi = if (launch != null) {
            // requestCode = id: each notification keeps its OWN target intent
            // (a shared requestCode would collapse them all onto the last one).
            PendingIntent.getActivity(
                context, id, launch,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        } else null
        val built: Notification = NotificationCompat.Builder(context, EVENT_CHANNEL_ID)
            .setContentTitle(title)
            .apply { if (!body.isNullOrEmpty()) setContentText(body) }
            .setSmallIcon(R.drawable.ic_stat_xprs)
            .apply { roundIcon(picture)?.let { setLargeIcon(it) } }
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .apply { if (pi != null) setContentIntent(pi) }
            .apply {
                if (n.isNullOrEmpty()) return@apply
                acts.forEachIndexed { i, act ->
                    val said = Intent(ACTION_ACT).setPackage(context.packageName)
                        .putExtra(EXTRA_N, n).putExtra(EXTRA_ACT, act)
                    addAction(
                        0, actLabels.getOrElse(i) { act },
                        PendingIntent.getBroadcast(
                            context, id * 8 + i, said,
                            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                        ),
                    )
                }
                if (acts.isNotEmpty()) setStyle(NotificationCompat.BigTextStyle().bigText(body ?: ""))
            }
            .apply {
                if (!n.isNullOrEmpty()) {
                    addExtras(android.os.Bundle().apply { putString(EXTRA_N, n) })
                }
            }
            .build()
        synchronized(postedEventIds) { postedEventIds.add(id) }
        nm.notify(aboutTag(wapp, convo, view), id, built)
    }
}
