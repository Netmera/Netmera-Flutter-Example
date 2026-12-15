/*
 * Copyright (c) 2026 Netmera Research.
 */

package com.netmera.demo.flutter.pushhistory

import android.content.Context
import android.os.Bundle
import com.netmera.NetmeraCarouselObject
import com.netmera.NetmeraPushObject
import com.netmera.callbacks.NMPushActionCallbacks
import com.netmera.demo.flutter.pushhistory.PushHistoryEntry.Source
import com.netmera.netmera_flutter_sdk.FNetmeraPushActionCallbacks

/** Records each SDK push callback, then passes it on unchanged to the plugin's own callbacks (and so to Dart). */
class PushHistoryPushActionCallbacks : NMPushActionCallbacks {

    private val delegate: NMPushActionCallbacks = FNetmeraPushActionCallbacks()

    override fun onPushRegister(context: Context?, gcmSenderId: String?, pushToken: String?) {
        delegate.onPushRegister(context, gcmSenderId, pushToken)
    }

    override fun onPushReceive(context: Context?, bundle: Bundle?, netmeraPushObject: NetmeraPushObject?) {
        PushHistoryStore.recordCallback(bundle, netmeraPushObject, Source.SDK_RECEIVE)
        delegate.onPushReceive(context, bundle, netmeraPushObject)
    }

    override fun onPushOpen(context: Context?, bundle: Bundle?, netmeraPushObject: NetmeraPushObject?) {
        PushHistoryStore.recordCallback(bundle, netmeraPushObject, Source.SDK_OPEN)
        delegate.onPushOpen(context, bundle, netmeraPushObject)
    }

    override fun onPushDismiss(context: Context?, bundle: Bundle?, netmeraPushObject: NetmeraPushObject?) {
        PushHistoryStore.recordCallback(bundle, netmeraPushObject, Source.SDK_DISMISS)
        delegate.onPushDismiss(context, bundle, netmeraPushObject)
    }

    override fun onPushButtonClicked(context: Context?, bundle: Bundle?, netmeraPushObject: NetmeraPushObject?) {
        PushHistoryStore.recordCallback(bundle, netmeraPushObject, Source.SDK_BUTTON)
        delegate.onPushButtonClicked(context, bundle, netmeraPushObject)
    }

    override fun onCarouselObjectSelected(
        context: Context?,
        bundle: Bundle?,
        netmeraPushObject: NetmeraPushObject?,
        selectedIndex: Int,
        netmeraCarouselObject: NetmeraCarouselObject?,
    ) {
        PushHistoryStore.recordCallback(bundle, netmeraPushObject, Source.SDK_CAROUSEL)
        delegate.onCarouselObjectSelected(context, bundle, netmeraPushObject, selectedIndex, netmeraCarouselObject)
    }
}
