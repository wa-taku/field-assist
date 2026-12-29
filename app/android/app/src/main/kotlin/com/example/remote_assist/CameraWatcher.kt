package com.example.remote_assist

import android.app.AppOpsManager
import android.content.Context
import android.hardware.camera2.CameraManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import io.flutter.plugin.common.EventChannel

/**
 * カメラの撮影が続いているかを、1秒ごとに伝える。
 *
 * ほかのアプリがカメラを使うと、映像の部品はそのまま止まり、空いても戻らず、止まったことも知らせない。
 */
class CameraWatcher(private val context: Context) : EventChannel.StreamHandler {
    private val cameras = context.getSystemService(CameraManager::class.java)
    private val ops = context.getSystemService(AppOpsManager::class.java)
    private val timer = Handler(Looper.getMainLooper())
    private val busy = mutableSetOf<String>()
    private var events: EventChannel.EventSink? = null

    /** アプリの画面が見えているか。 */
    var visible = false

    private val report = object : Runnable {
        override fun run() {
            events?.success(state())
            timer.postDelayed(this, INTERVAL)
        }
    }

    private val availability = object : CameraManager.AvailabilityCallback() {
        override fun onCameraAvailable(id: String) {
            busy -= id
        }

        override fun onCameraUnavailable(id: String) {
            busy += id
        }
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        stop()
        // 自分がカメラを使っているかを調べられるのは、Android 10以降
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        events = sink
        cameras.registerAvailabilityCallback(availability, timer)
        timer.postDelayed(report, INTERVAL)
    }

    override fun onCancel(arguments: Any?) = stop()

    fun stop() {
        if (events == null) return
        events = null
        timer.removeCallbacks(report)
        cameras.unregisterAvailabilityCallback(availability)
        busy.clear()
    }

    private fun state() = when {
        ops.isOpActive(AppOpsManager.OPSTR_CAMERA, Process.myUid(), context.packageName) -> "on"
        // 画面が見えず、通話もしていない間は、開こうとしてもAndroidに断られる
        busy.isEmpty() && (visible || CallService.running) -> "free"
        else -> "taken"
    }

    private companion object {
        const val INTERVAL = 1000L
    }
}
