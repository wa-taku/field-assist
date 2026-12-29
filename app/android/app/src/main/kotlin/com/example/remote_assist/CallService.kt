package com.example.remote_assist

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log

/**
 * 通話中だけ動かす。画面を消したり、ほかのアプリを開いたりしても、カメラとマイクを使い続けられる。
 *
 * これがないと、アプリが見えなくなってしばらくすると、Androidがカメラを止め、マイクを無音にする。
 * 動いている間は、通知を出し続ける決まり。
 */
class CallService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            show(intent!!)
        } catch (error: RuntimeException) {
            // 許可が取り消されたときなど。画面をつけている間は、通話を続けられる
            Log.w(TAG, "could not keep the call in the background", error)
            stopSelf()
            return START_NOT_STICKY
        }
        if (wakeLock == null) holdCpu()
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        wakeLock?.release()
        wakeLock = null
        running = false
        super.onDestroy()
    }

    private fun show(intent: Intent) {
        val notification = notification(
            intent.getStringExtra(TITLE).orEmpty(),
            intent.getStringExtra(TEXT).orEmpty(),
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val camera = if (intent.getBooleanExtra(CAMERA, false)) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
            } else {
                0
            }
            startForeground(ID, notification, camera or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
        } else {
            startForeground(ID, notification)
        }
        running = true
    }

    private fun notification(title: String, text: String): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL, title, NotificationManager.IMPORTANCE_LOW),
            )
            Notification.Builder(this, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        val open = packageManager.getLaunchIntentForPackage(packageName)
        return builder
            .setSmallIcon(R.drawable.ic_call)
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(Notification.CATEGORY_CALL)
            .setOngoing(true)
            .setContentIntent(PendingIntent.getActivity(this, 0, open, PendingIntent.FLAG_IMMUTABLE))
            .build()
    }

    // 通話の長さは決まっていないので、時間では切らない。通話が終わるとonDestroyで放す
    @SuppressLint("WakelockTimeout")
    private fun holdCpu() {
        wakeLock = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "remote_assist:call")
            .apply { acquire() }
    }

    companion object {
        private const val TAG = "CallService"
        private const val CHANNEL = "call"
        private const val ID = 1
        private const val CAMERA = "camera"
        private const val TITLE = "title"
        private const val TEXT = "text"

        /** 画面が見えなくても、カメラとマイクを使える状態か。 */
        var running = false
            private set

        /** アプリの画面が見えている間に呼ぶ。見えていないと、Androidに断られる。 */
        fun start(context: Context, camera: Boolean, title: String, text: String): Boolean = try {
            context.startService(
                Intent(context, CallService::class.java)
                    .putExtra(CAMERA, camera).putExtra(TITLE, title).putExtra(TEXT, text),
            ) != null
        } catch (error: IllegalStateException) {
            Log.w(TAG, "could not start in the background", error)
            false
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, CallService::class.java))
        }
    }
}
