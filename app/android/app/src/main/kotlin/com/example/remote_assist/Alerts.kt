package com.example.remote_assist

import android.content.Context
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.util.Log

/** 通信が切れたことと、戻ったことを、音と振動で知らせる。音声フォーカスを取らないので、通話は止まらない。 */
class Alerts(private val context: Context) {
    private val main = Handler(Looper.getMainLooper())

    fun play(lost: Boolean) {
        vibrate(if (lost) longArrayOf(0, 300, 150, 300) else longArrayOf(0, 120))
        try {
            val audio = context.getSystemService(AudioManager::class.java)
            // 通話中は、通話の音と同じ出口から鳴らす
            val inCall = audio.mode == AudioManager.MODE_IN_COMMUNICATION
            val tone = ToneGenerator(
                if (inCall) AudioManager.STREAM_VOICE_CALL else AudioManager.STREAM_MUSIC,
                ToneGenerator.MAX_VOLUME,
            )
            tone.startTone(if (lost) ToneGenerator.TONE_PROP_NACK else ToneGenerator.TONE_PROP_ACK)
            main.postDelayed(tone::release, 1000)
        } catch (error: RuntimeException) {
            Log.w("Alerts", "could not play the tone", error) // 音の出口が足りないとき
        }
    }

    private fun vibrate(pattern: LongArray) {
        val vibrator = context.getSystemService(Vibrator::class.java) ?: return
        if (Build.VERSION.SDK_INT >= 26) {
            vibrator.vibrate(VibrationEffect.createWaveform(pattern, -1))
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(pattern, -1)
        }
    }
}
