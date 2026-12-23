package com.xprs.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel

/**
 * Foreground service that keeps the app process alive (with a persistent
 * notification) so background wapps keep receiving with the screen off / app
 * backgrounded. It drives a periodic heartbeat into Dart ('onTick' on the
 * bg_service channel) because Dart Timers are throttled in the background
 * while this native Handler is not — see BackgroundWappManager.tickAllFromNative.
 */
class BgService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var wifiLockMode: Int = -1
    private var multicastLock: WifiManager.MulticastLock? = null

    /**
     * Screen state, straight from the system. Dart cannot see this while it is
     * headless (there is no Activity to receive a lifecycle event), and the
     * screen is the single biggest input to "is anybody waiting for this".
     */
    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val on = when (intent?.action) {
                Intent.ACTION_SCREEN_ON, Intent.ACTION_USER_PRESENT -> true
                Intent.ACTION_SCREEN_OFF -> false
                else -> return
            }
            try {
                (XprsApplication.bgChannel ?: MainActivity.channel)
                    ?.invokeMethod("power.screen", on)
            } catch (_: Throwable) {
            }
        }
    }

    private val ticker = object : Runnable {
        override fun run() {
            // In the saving tiers there is no standing wake lock (see
            // applyTier), so the tick takes one for itself: held until Dart
            // answers the tick (milliseconds), capped so a Dart side that
            // never answers cannot leak it. It was a flat 3 s, which at a
            // 10 s tick kept the CPU awake 30% of the time for work that
            // takes a few milliseconds.
            val transient = if (tickWakeLock) wakeLock else null
            try {
                transient?.acquire(TICK_LOCK_CAP_MS)
            } catch (_: Throwable) {
            }
            try {
                // Prefer the shared channel (set whether the engine is headless
                // from boot or owned by the Activity); fall back to the Activity's.
                (XprsApplication.bgChannel ?: MainActivity.channel)
                    ?.invokeMethod("onTick", null, object : MethodChannel.Result {
                        override fun success(result: Any?) = onTickAnswered(transient)
                        override fun error(code: String, msg: String?, details: Any?) =
                            onTickAnswered(transient)
                        override fun notImplemented() = onTickAnswered(transient)
                    })
            } catch (_: Throwable) {
            }
            handler.postDelayed(this, tickMs)
        }
    }

    /** Dart finished the tick: give the CPU back, and make sure Dart has the
     *  screen state. The first `power.screen` is sent from onStartCommand,
     *  which on a headless boot runs before Dart's handler exists, so the
     *  message is lost and Dart's default (`screen on`, hence `active`) stands
     *  all night. The first answered tick is proof the handler is there. */
    private fun onTickAnswered(transient: PowerManager.WakeLock?) {
        try {
            if (transient != null && transient.isHeld && tickWakeLock) transient.release()
        } catch (_: Throwable) {
        }
        if (!screenSynced) {
            screenSynced = true
            try {
                val pm = getSystemService(POWER_SERVICE) as PowerManager
                (XprsApplication.bgChannel ?: MainActivity.channel)
                    ?.invokeMethod("power.screen", pm.isInteractive)
            } catch (_: Throwable) {
            }
        }
    }

    private var screenSynced = false

    /**
     * Apply a tier published by Dart's PowerState. Four dials, none of which
     * can stop delivery: how often the heartbeat fires, whether the CPU wake
     * lock stands or is taken per tick, how hard the WiFi radio is held, and
     * whether the WiFi chip's broadcast filter is off.
     *
     * The multicast lock used to be held for the life of the service ("the
     * LAN discovery is broadcast, and dropping it makes the device deaf to
     * its neighbours"). It also makes the SoC wake for every ARP, mDNS and
     * SSDP frame on the LAN, several a second on a home network, all night,
     * which was the one wake source left after the standing wake lock went
     * (docs/performance.md 8.23). In the saving tiers it is released: the
     * device still SENDS its LAN beacon (broadcast transmit needs no lock)
     * and still receives unicast, so a neighbour that heard it reaches it;
     * it only stops overhearing the others' broadcasts until the screen or
     * the charger comes back.
     */
    fun applyTier(t: String) {
        tier = t
        val saving = t == "battery" || t == "low"
        holdMulticast(!saving)
        tickMs = when (t) {
            "battery" -> 10_000L
            "low" -> 30_000L
            else -> 2_000L
        }
        tickWakeLock = saving
        val wl = wakeLock
        if (wl != null) {
            // Saving: drop the standing lock (the ticker takes a bounded one).
            // Otherwise: hold it, as this service always did.
            try {
                if (saving && wl.isHeld) wl.release()
                // Unconditional: if a tick's timed acquire is still held at
                // this moment, a guarded acquire was skipped and the pending
                // timeout then released the lock, leaving `active` with no
                // standing lock at all. acquire() without a timeout cancels
                // that pending release.
                if (!saving) wl.acquire()
            } catch (_: Throwable) {
            }
        }
        @Suppress("DEPRECATION")
        val mode = if (saving) WifiManager.WIFI_MODE_FULL else WifiManager.WIFI_MODE_FULL_HIGH_PERF
        ensureWifiLock(mode)
        // Re-arm at the new cadence rather than waiting out the old one.
        handler.removeCallbacks(ticker)
        handler.postDelayed(ticker, tickMs)
    }

    /**
     * A WifiLock's mode is fixed at creation, so a mode change means a new
     * lock. High-performance keeps the radio out of power-save so the device
     * stays REACHABLE (incoming seeds, pushed data) — worth its cost while
     * somebody is looking or the phone is on a charger, not at 4 a.m. on
     * battery, where a plain full lock still keeps WiFi associated.
     */
    private fun ensureWifiLock(mode: Int) {
        if (wifiLock != null && wifiLockMode == mode) return
        val wm = applicationContext.getSystemService(WIFI_SERVICE) as WifiManager
        val old = wifiLock
        try {
            @Suppress("DEPRECATION")
            val fresh = wm.createWifiLock(mode, "aurora:wifi")
                .apply { setReferenceCounted(false); acquire() }
            wifiLock = fresh
            wifiLockMode = mode
        } catch (_: Throwable) {
            return
        }
        try { if (old != null && old.isHeld) old.release() } catch (_: Throwable) {}
    }

    /** Hold or release the multicast lock; idempotent, never throws. */
    private fun holdMulticast(hold: Boolean) {
        val ml = multicastLock ?: return
        try {
            if (hold && !ml.isHeld) ml.acquire()
            if (!hold && ml.isHeld) ml.release()
        } catch (_: Throwable) {
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val text = intent?.getStringExtra("text") ?: getString(R.string.bg_running)
        // A refused foreground start (a background-start restriction, an OEM
        // rule, a type whose prerequisite permission is missing) must not
        // crash the process: XPRS keeps running in the foreground without
        // the service, and Dart asks again on the next hold.
        try {
            startAsForeground(text)
        } catch (e: Throwable) {
            Log.w(TAG, "startForeground refused: ${e.message}")
            stopSelf()
            return START_NOT_STICKY
        }

        // There may be no Activity (boot/system restart), so make sure a cached
        // Flutter engine exists and has the native BLE/WiFi bridges attached.
        XprsApplication.instance?.ensureFlutterEngine()
        if (wakeLock == null) {
            val pm = getSystemService(POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "aurora:bg")
                .apply { setReferenceCounted(false); acquire() }
        }
        // Keep WiFi fully powered with the screen off. The wake lock alone keeps
        // the CPU running, but WiFi power-save still stops the device from
        // serving INCOMING connections (Blossom / BitTorrent seeds) and adds
        // latency to pushed APRS-IS data. A high-perf WiFi lock keeps the radio
        // up so a backgrounded/asleep device stays reachable by other devices.
        @Suppress("DEPRECATION")
        ensureWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF)
        // Reticulum finds peers on the LAN with UDP broadcast, and Android's
        // WiFi chip drops broadcast/multicast frames before userspace unless a
        // multicast lock is held. MainActivity held one — but only while the
        // Activity existed, so with the screen off (or after a boot with no
        // UI) the device went deaf to its own neighbours. This service holds
        // it in the tiers where somebody is there to hear (applyTier).
        if (multicastLock == null) {
            try {
                val wm = applicationContext.getSystemService(WIFI_SERVICE) as WifiManager
                multicastLock = wm.createMulticastLock("aurora-rns-lan-bg")
                    .apply { setReferenceCounted(false) }
            } catch (_: Throwable) {
            }
        }
        if (!screenReceiverOn) {
            try {
                registerReceiver(
                    screenReceiver,
                    IntentFilter().apply {
                        addAction(Intent.ACTION_SCREEN_ON)
                        addAction(Intent.ACTION_SCREEN_OFF)
                        addAction(Intent.ACTION_USER_PRESENT)
                    },
                )
                screenReceiverOn = true
            } catch (_: Throwable) {
            }
        }
        live = this
        screenSynced = false
        // Broadcasts only fire on a CHANGE. A service started at boot in the
        // middle of the night would otherwise sit at the `active` tier until
        // somebody happened to turn the screen on and off again, which is the
        // exact night this work exists to make cheaper.
        try {
            val pm2 = getSystemService(POWER_SERVICE) as PowerManager
            (XprsApplication.bgChannel ?: MainActivity.channel)
                ?.invokeMethod("power.screen", pm2.isInteractive)
        } catch (_: Throwable) {
        }
        // A restart (START_STICKY, or a second start intent) must not silently
        // return the process to full price: re-apply whatever tier Dart last
        // published.
        applyTier(tier)
        handler.removeCallbacks(ticker)
        handler.postDelayed(ticker, tickMs)
        return START_STICKY
    }

    override fun onDestroy() {
        handler.removeCallbacks(ticker)
        if (screenReceiverOn) {
            try { unregisterReceiver(screenReceiver) } catch (_: Throwable) {}
            screenReceiverOn = false
        }
        if (live === this) live = null
        wifiLockMode = -1
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        wifiLock?.let { if (it.isHeld) it.release() }
        wifiLock = null
        multicastLock?.let { if (it.isHeld) it.release() }
        multicastLock = null
        super.onDestroy()
    }

    /** Redraws the ongoing notification with [text], without a new start. */
    /** Work in hand (a collection being made: 0-100), drawn as a bar under
     *  the text; -1 for none. */
    private var progress = -1

    private fun showText(text: String, p: Int = progress) {
        progress = p
        val nm = getSystemService(NotificationManager::class.java) ?: return
        try {
            nm.notify(NOTIF_ID, buildNotification(text))
        } catch (e: Throwable) {
            Log.w(TAG, "notification update failed: ${e.message}")
        }
    }

    private fun startAsForeground(text: String) {
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        } else {
            0
        }
        ServiceCompat.startForeground(this, NOTIF_ID, buildNotification(text), type)
    }

    private fun buildNotification(text: String): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(NotificationManager::class.java)
            if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                nm.createNotificationChannel(
                    NotificationChannel(
                        CHANNEL_ID,
                        getString(R.string.bg_channel),
                        NotificationManager.IMPORTANCE_LOW,
                    ).apply {
                        // Status, not news: the ongoing keep-alive must never
                        // put a dot on the launcher icon. Only aurora_events
                        // (real messages) may badge.
                        setShowBadge(false)
                    },
                )
                // The pre-badge-policy channel; its settings are sticky, so a
                // rename is the only way existing installs lose the dot.
                nm.deleteNotificationChannel("aurora_bg")
            }
        }
        // A tap opens the app on its main screen. The stations the text
        // counts ("Active as X1ABCD · 157 in 24 h") are a button of their own,
        // which opens the Mesh wapp that lists them: Android cannot make part
        // of a notification's text tappable, so the count after the dot is
        // drawn as the button. Both are xprs://open links, as event
        // notifications use (BgBridge.notify), and land through
        // DeepLinkService.
        fun open(query: String, code: Int): PendingIntent {
            val i = (packageManager.getLaunchIntentForPackage(packageName)
                ?: Intent(this, MainActivity::class.java)).apply {
                action = Intent.ACTION_VIEW
                data = android.net.Uri.parse("xprs://open?$query")
            }
            return PendingIntent.getActivity(
                this, code, i,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        }
        val dot = text.lastIndexOf(" \u00b7 ")
        val body = if (dot > 0) text.substring(0, dot) else text
        val reachable = if (dot > 0) text.substring(dot + 3).trim() else ""
        val b = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("XPRS")
            .setContentText(body)
            .setSmallIcon(R.drawable.ic_stat_xprs)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(open("home=1", 0))
        if (reachable.isNotEmpty()) b.addAction(0, reachable, open("wapp=mesh", 1))
        if (progress in 0..100) b.setProgress(100, progress, false)
        else if (progress == -2) b.setProgress(0, 0, true) // size not known yet
        return b.build()
    }

    companion object {
        // Renamed from "aurora_bg": channel settings are immutable once
        // created, and the old channel badged the launcher icon forever.
        private const val TAG = "BgService"
        private const val CHANNEL_ID = "aurora_service"
        private const val NOTIF_ID = 7001
        /** The most a tick may hold the CPU if Dart never answers. */
        private const val TICK_LOCK_CAP_MS = 1_500L
        /** The heartbeat period, set by [applyTier]. 2 s is the active rate
         *  this service always used; the saving tiers stretch it. Riders
         *  tolerate that: the BLE watchdogs trigger on 120-150 s of silence
         *  and catch-up self-gates. Inbound events do not wait for a tick. */
        @Volatile private var tickMs = 2000L

        /** In the saving tiers the ticker takes a bounded wake lock instead of
         *  the service holding one permanently. */
        @Volatile private var tickWakeLock = false

        /** Last tier published by Dart, re-applied on every (re)start. */
        @Volatile private var tier = "active"

        /** The running service, so a tier can be applied without an Intent;
         *  read by MainActivity to know whether the service holds the locks. */
        @Volatile var live: BgService? = null
            private set

        private var screenReceiverOn = false

        /** Called from the bg_service channel when the notification text
         *  changes: "Active as X1ABCD · 157 in 24 h". */
        fun setText(t: String, progress: Int = -1) {
            if (t.isEmpty()) return
            live?.let { s -> s.handler.post { s.showText(t, progress) } }
        }

        /** Called from the bg_service channel when Dart's PowerState changes. */
        fun setTier(t: String) {
            tier = t
            live?.let { s -> s.handler.post { s.applyTier(t) } }
        }
        const val ACTION_START_FROM_BOOT = "com.xprs.app.START_FROM_BOOT"

        /** Start the service from the boot receiver (no Activity available). */
        fun startFromBoot(context: Context) {
            val i = Intent(context, BgService::class.java).apply {
                action = ACTION_START_FROM_BOOT
                putExtra("text", context.getString(R.string.bg_tagline))
            }
            ContextCompat.startForegroundService(context, i)
        }
    }
}
