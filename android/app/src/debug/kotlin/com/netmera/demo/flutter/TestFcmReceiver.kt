package com.netmera.demo.flutter

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingReceiver

/**
 * Debug builds only. Only Google Play services may send an FCM message to the Firebase Messaging
 * receiver, so host tests send it here (`adb shell am broadcast`) and it is passed on unchanged.
 */
class TestFcmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val message = intent.extras ?: return
        context.sendBroadcast(Intent(context, FlutterFirebaseMessagingReceiver::class.java).putExtras(message))
    }
}
