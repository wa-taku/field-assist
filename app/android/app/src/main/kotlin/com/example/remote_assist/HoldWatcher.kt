package com.example.remote_assist

import android.content.Context
import android.media.AudioManager
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel

/** 電話などに音声を使われて、話せなくなったかを調べ、変わったときに伝える。 */
class HoldWatcher(context: Context) : EventChannel.StreamHandler {
    private val audio = context.getSystemService(AudioManager::class.java)
    private val timer = Handler(Looper.getMainLooper())
    private var events: EventChannel.EventSink? = null
    private var held = false

    /** アプリの画面が見えているか。 */
    var visible = false

    // 知らせを受け取る仕組みは、Androidの版ごとに違う。1秒ごとに調べれば、どの版でも同じに動く
    private val check = object : Runnable {
        override fun run() {
            val now = isHeld()
            if (now != held) {
                held = now
                events?.success(now)
            }
            timer.postDelayed(this, INTERVAL)
        }
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        stop()
        events = sink
        check.run()
    }

    override fun onCancel(arguments: Any?) = stop()

    fun stop() {
        timer.removeCallbacks(check)
        events = null
        held = false
    }

    private fun isHeld() = audio.mode == AudioManager.MODE_IN_CALL || isMicrophoneTaken()

    /**
     * 通話アプリの電話では、OSが片方のアプリのマイクを無音にする。
     *
     * どちらがこのアプリのものかは教えてもらえない。画面が見えているアプリが優先される決まりから判断する。
     */
    private fun isMicrophoneTaken(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        val calls = audio.activeRecordingConfigurations
            .filter { it.clientAudioSource == MediaRecorder.AudioSource.VOICE_COMMUNICATION }
        return calls.any { it.isClientSilenced } && (!visible || calls.all { it.isClientSilenced })
    }

    private companion object {
        const val INTERVAL = 1000L
    }
}
