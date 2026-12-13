package com.cheritech.puzzleleague

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.os.Build

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.cheritech.puzzleleague/device")
            .setMethodCallHandler { call, result ->
                if (call.method == "isEmulator") {
                    val fingerprint = Build.FINGERPRINT.lowercase()
                    val model = Build.MODEL.lowercase()
                    val emulator = fingerprint.contains("generic") ||
                        fingerprint.contains("emulator") ||
                        model.contains("emulator") ||
                        model.contains("sdk")
                    result.success(emulator)
                } else {
                    result.notImplemented()
                }
            }
    }
}
