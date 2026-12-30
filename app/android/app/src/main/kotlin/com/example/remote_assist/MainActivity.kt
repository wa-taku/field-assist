package com.example.remote_assist

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val hold by lazy { HoldWatcher(applicationContext) }
    private val camera by lazy { CameraWatcher(applicationContext) }
    private val alerts by lazy { Alerts(applicationContext) }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "remote_assist/hold").setStreamHandler(hold)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "remote_assist/camera").setStreamHandler(camera)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "remote_assist/alerts")
            .setMethodCallHandler { call, result ->
                alerts.play(lost = call.argument<Boolean>("lost") == true)
                result.success(null)
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "remote_assist/call")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> result.success(
                        CallService.start(
                            this,
                            camera = call.argument<Boolean>("camera") == true,
                            title = call.argument<String>("title").orEmpty(),
                            text = call.argument<String>("text").orEmpty(),
                        ),
                    )
                    "stop" -> {
                        CallService.stop(this)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onStart() {
        super.onStart()
        tellWatchers(true)
    }

    override fun onStop() {
        tellWatchers(false)
        super.onStop()
    }

    private fun tellWatchers(visible: Boolean) {
        camera.visible = visible
        hold.visible = visible
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        // 通話の処理ごと終わるので、カメラとマイクも放す
        CallService.stop(this)
        hold.stop()
        camera.stop()
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
