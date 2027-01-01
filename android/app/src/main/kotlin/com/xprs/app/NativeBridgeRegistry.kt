package com.xprs.app

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine

/**
 * Application-owned native bridge registry for channels that must work from the
 * headless/background engine as well as the UI.
 *
 * Keeping one bridge set per FlutterEngine prevents Activity attach/detach from
 * spawning duplicate BLE scanners/advertisers. Duplicate scanners were able to
 * keep posting events into detached FlutterJNI instances and starve the UI.
 */
object NativeBridgeRegistry {
    private const val TAG = "NativeBridgeRegistry"

    private var engine: FlutterEngine? = null
    private var ble5: Ble5? = null
    private var wifiDirect: WifiDirect? = null

    @Synchronized
    fun attach(context: Context, flutterEngine: FlutterEngine) {
        val appContext = context.applicationContext

        if (engine === flutterEngine && ble5 != null && wifiDirect != null) {
            BgBridge.attach(appContext, flutterEngine)
            UpdateBridge.attach(appContext, flutterEngine)
            UsbSerial.attach(appContext, flutterEngine)
            UsbRadio.attach(appContext, flutterEngine)
            ShareBridge.attach(appContext, flutterEngine)
            FileHashBridge.attach(flutterEngine)
            return
        }

        if (engine != null && engine !== flutterEngine) {
            disposeLocked()
        }

        BgBridge.attach(appContext, flutterEngine)
        // The update channel is attached here, not in MainActivity, so it also
        // exists on the headless engine an always-on station runs on.
        UpdateBridge.attach(appContext, flutterEngine)
        // USB serial for the flasher: a Context is all it needs, so it lives
        // here with the other engine-scoped bridges.
        UsbSerial.attach(appContext, flutterEngine)
            UsbRadio.attach(appContext, flutterEngine)
        // Share's APK path and hotspot screen: the web portal can come back at
        // boot on the headless engine, so its channel lives here too.
        ShareBridge.attach(appContext, flutterEngine)
        // A collection's files hashed by the platform: the job runs with the
        // screen off, on the headless engine too.
        FileHashBridge.attach(flutterEngine)
        ble5 = Ble5(appContext, flutterEngine.dartExecutor.binaryMessenger)
        wifiDirect = WifiDirect(appContext, flutterEngine.dartExecutor.binaryMessenger)
        engine = flutterEngine
        Log.d(TAG, "native bridges attached")
    }

    @Synchronized
    fun dispose(flutterEngine: FlutterEngine) {
        if (engine !== flutterEngine) return
        disposeLocked()
    }

    @Synchronized
    fun hasEngine(flutterEngine: FlutterEngine): Boolean = engine === flutterEngine

    /**
     * Switch our Bluetooth off for good, before this process ends itself, and
     * call [then] on the main thread when the chip has had time to hear it.
     *
     * A process that dies while it advertises leaves the clean-up to Android:
     * the Bluetooth service stops the dead app's advertising in one burst, and
     * a chip that does not answer in ten seconds takes the whole service down,
     * with a system dialog about it (TANK2, 2026-12-23, on a profile change).
     * The bridge stays attached, and inert, so nothing starts a new one.
     */
    fun radioOff(then: () -> Unit) {
        val ui = Handler(Looper.getMainLooper())
        var called = false
        val once = Runnable {
            if (!called) {
                called = true
                then()
            }
        }
        val radio = synchronized(this) { ble5 }
        if (radio == null) {
            ui.post(once)
            return
        }
        // Never waited for longer: a stuck stack must not keep the app open.
        ui.postDelayed(once, 2_000)
        // Stopping advertising is answered later, by a callback of the stack.
        radio.dispose { ui.postDelayed(once, 400) }
    }

    private fun disposeLocked() {
        try {
            ble5?.dispose()
        } catch (t: Throwable) {
            Log.w(TAG, "BLE dispose failed: ${t.message}")
        }
        try {
            wifiDirect?.dispose()
        } catch (t: Throwable) {
            Log.w(TAG, "WiFi Direct dispose failed: ${t.message}")
        }
        engine?.let { UpdateBridge.dispose(it) }
        engine?.let { UsbSerial.dispose(it) }
        engine?.let { UsbRadio.dispose(it) }
        engine?.let { ShareBridge.dispose(it) }
        engine?.let { FileHashBridge.dispose(it) }
        ble5 = null
        wifiDirect = null
        engine = null
        Log.d(TAG, "native bridges disposed")
    }
}
