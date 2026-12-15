///
/// Copyright (c) 2022 Inomera Research.
///

package com.netmera.demo.flutter

import com.netmera.demo.flutter.pushhistory.PushHistoryChannel
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {

    private var pushHistoryChannel: PushHistoryChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        pushHistoryChannel = PushHistoryChannel(flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        pushHistoryChannel?.detach()
        pushHistoryChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
