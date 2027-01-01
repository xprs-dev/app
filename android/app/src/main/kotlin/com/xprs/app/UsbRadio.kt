package com.xprs.app

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbManager
import android.os.Build
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Software radios on USB. Android says what is plugged in, asks the person, and
 * opens the device; its file is handed to the core, which drives the radio on an
 * isolate of its own (core `usb_port_io.dart`). Four million bytes a second never
 * pass through here.
 *
 * Which devices are radios is the core's to know: Dart asks with its list.
 */
object UsbRadio {
    private const val TAG = "UsbRadio"
    const val CHANNEL = "com.xprs.app/usb_radio"
    private const val ACTION_PERMISSION = "com.xprs.app.USB_RADIO_PERMISSION"

    private var channel: MethodChannel? = null
    private var engine: FlutterEngine? = null
    private var appContext: Context? = null
    private var receiver: BroadcastReceiver? = null
    private val open = HashMap<String, UsbDeviceConnection>()
    private val asked = HashMap<String, MethodChannel.Result>()

    @Synchronized
    fun attach(context: Context, flutterEngine: FlutterEngine) {
        if (engine === flutterEngine && channel != null) return
        appContext = context
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .also { ch -> ch.setMethodCallHandler { call, result -> handle(context, call, result) } }
        engine = flutterEngine
        listen(context)
    }

    @Synchronized
    fun dispose(flutterEngine: FlutterEngine) {
        if (engine !== flutterEngine) return
        for (c in open.values) c.close()
        open.clear()
        receiver?.let { r -> try { appContext?.unregisterReceiver(r) } catch (_: IllegalArgumentException) {} }
        receiver = null
        channel?.setMethodCallHandler(null)
        channel = null
        engine = null
    }

    private fun manager(c: Context) = c.getSystemService(Context.USB_SERVICE) as? UsbManager

    private fun handle(context: Context, call: MethodCall, result: MethodChannel.Result) {
        val m = manager(context)
        val name = call.argument<String>("name") ?: ""
        val device = m?.deviceList?.get(name)
        when (call.method) {
            "list" -> {
                // The folder a simulated radio is put in, over the cable (radio-air).
                context.getExternalFilesDir(null)
                // vendor * 65536 + product, of each radio the core can drive.
                val kinds = (call.argument<List<Any>>("kinds") ?: emptyList()).map { (it as Number).toInt() }.toSet()
                result.success((m?.deviceList?.values ?: emptyList<UsbDevice>())
                    .filter { kinds.contains(it.vendorId * 65536 + it.productId) }
                    .map { mapOf(
                        "name" to it.deviceName, "vendor" to it.vendorId, "product" to it.productId,
                        "label" to (it.productName ?: ""), "allowed" to m!!.hasPermission(it)) })
            }
            "allow" -> when {
                m == null || device == null -> result.success(false)
                m.hasPermission(device) -> result.success(true)
                else -> {
                    asked.put(name, result)?.success(false)
                    val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                        (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
                    m.requestPermission(device, PendingIntent.getBroadcast(
                        context, 1, Intent(ACTION_PERMISSION).setPackage(context.packageName), flags))
                }
            }
            "open" -> {
                val c = open[name] ?: if (device != null && m.hasPermission(device)) m.openDevice(device) else null
                if (c != null) open[name] = c
                result.success(c?.fileDescriptor ?: -1)
            }
            // Called once the core has let go of the file.
            "close" -> { open.remove(name)?.close(); result.success(null) }
            else -> result.notImplemented()
        }
    }

    private fun listen(context: Context) {
        if (receiver != null) return
        val r = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                val device = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU)
                    intent?.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
                else @Suppress("DEPRECATION") intent?.getParcelableExtra(UsbManager.EXTRA_DEVICE)
                val name = device?.deviceName ?: return
                when (intent?.action) {
                    ACTION_PERMISSION -> asked.remove(name)
                        ?.success(intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false))
                    // Pulled out while Android was asking: nobody answers that any more.
                    UsbManager.ACTION_USB_DEVICE_DETACHED -> asked.remove(name)?.success(false)
                }
                channel?.invokeMethod("changed", null)
            }
        }
        val f = IntentFilter().apply {
            addAction(ACTION_PERMISSION)
            addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(r, f, Context.RECEIVER_EXPORTED)
        } else {
            context.registerReceiver(r, f)
        }
        receiver = r
        Log.d(TAG, "usb radio bridge attached")
    }
}
