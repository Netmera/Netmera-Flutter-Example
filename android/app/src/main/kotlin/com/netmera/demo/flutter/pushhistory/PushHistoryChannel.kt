/*
 * Copyright (c) 2026 Netmera Research.
 */

package com.netmera.demo.flutter.pushhistory

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The Dart Push History page's channel to [PushHistoryStore]. The FCM/HMS foreground message handlers
 * (which run in Dart) record through it; SDK callbacks are recorded natively by [PushHistoryPushActionCallbacks].
 */
class PushHistoryChannel(messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val listener: () -> Unit = { channel.invokeMethod("changed", null) }

    init {
        channel.setMethodCallHandler(this)
        PushHistoryStore.addListener(listener)
    }

    fun detach() {
        PushHistoryStore.removeListener(listener)
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "entries" -> result.success(PushHistoryStore.entries.map { it.toBridgeMap() })
            "recordRemoteMessage" -> {
                val data = call.argument<Map<String, Any?>>("data")
                val source = when (call.argument<String>("source")) {
                    "fcm" -> PushHistoryEntry.Source.FCM
                    "hms" -> PushHistoryEntry.Source.HMS
                    else -> null
                }
                if (data == null || source == null) {
                    result.error("bad_args", "data and source (fcm or hms) are required", null)
                    return
                }
                PushHistoryStore.recordMessage(data, source)
                result.success(null)
            }
            "remove" -> {
                val id = call.argument<String>("id")
                if (id == null) {
                    result.error("bad_args", "id is required", null)
                    return
                }
                PushHistoryStore.remove(id)
                result.success(null)
            }
            "clear" -> {
                PushHistoryStore.clear()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private companion object {
        const val CHANNEL_NAME = "netmera_demo/push_history"
    }
}
