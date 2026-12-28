package com.example.remote_assist

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        // 通話の処理ごと終わるので、カメラとマイクも放す
        CallService.stop(this)
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
