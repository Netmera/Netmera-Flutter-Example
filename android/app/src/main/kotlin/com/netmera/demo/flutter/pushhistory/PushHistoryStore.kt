/*
 * Copyright (c) 2026 Netmera Research.
 */

package com.netmera.demo.flutter.pushhistory

import android.app.ActivityManager
import android.content.Context
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.AtomicFile
import android.util.Log
import com.google.gson.Gson
import com.netmera.NetmeraPushObject
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors
import kotlin.math.abs

/** One push, as seen by every hook that observed it (FCM/HMS message handler, SDK push callbacks). */
data class PushHistoryEntry(
    val id: String,
    /** Netmera identity (`piid`, else `pid#sts`) or a fingerprint of the payload. */
    val contentKey: String,
    /** The hook that first saved this push. Later hooks only add observations. */
    val savedFrom: Source,
    val payload: String,
    /** How close [payload] is to what the push provider delivered (the best one seen so far). */
    val payloadKind: PayloadKind,
    val title: String?,
    val body: String?,
    val observations: List<Observation>,
) {
    enum class Source(val label: String, val shortLabel: String) {
        FCM("FCM message", "FCM"),
        HMS("HMS message", "HMS"),
        SDK_RECEIVE("SDK onPushReceive", "SDK"),
        SDK_OPEN("SDK onPushOpen", "Open"),
        SDK_BUTTON("SDK onPushButtonClicked", "Button"),
        SDK_CAROUSEL("SDK onCarouselObjectSelected", "Carousel"),
        SDK_DISMISS("SDK onPushDismiss", "Dismiss");

        /** Interactions can happen long after delivery: they match without a time window and never create entries. */
        val isInteraction: Boolean get() = this in INTERACTIONS

        private companion object {
            val INTERACTIONS = setOf(SDK_OPEN, SDK_BUTTON, SDK_CAROUSEL, SDK_DISMISS)
        }
    }

    enum class PayloadKind(val fidelity: Int, val label: String) {
        RAW_MESSAGE(3, "raw RemoteMessage.data"),
        CALLBACK_BUNDLE(2, "SDK callback bundle (_nm)"),
        SDK_OBJECT(1, "NetmeraPushObject re-encoded with Gson — raw payload not captured"),
    }

    /** Process state when observed. */
    enum class AppState { FOREGROUND, BACKGROUND }

    data class Observation(val source: Source, val time: Long, val appState: AppState)

    val receivedAt: Long get() = observations.minOf { it.time }

    val sources: List<Source> get() = observations.map { it.source }

    val receivedInForeground: Boolean
        get() = observations.any { !it.source.isInteraction && it.appState == AppState.FOREGROUND }

    val wasOpened: Boolean
        get() = observations.any { it.source.isInteraction && it.source != Source.SDK_DISMISS }

    val wasDismissed: Boolean get() = Source.SDK_DISMISS in sources

    /** Widget URL when this is a widget push (popup widget type, or the "show widget" action). */
    val widgetUrl: String?
        get() {
            val nm = netmeraPayload(payload) ?: return null
            val action = nm.optJSONObject("act")
            val isWidget = nm.optInt("pt") == PUSH_TYPE_WEB_WIDGET || action?.optInt("at") == ACTION_SHOW_WIDGET
            return action?.optString("url")?.takeIf { isWidget && it.isNotBlank() }
        }

    /** The shape the Dart Push History page reads; same keys as the iOS bridge. */
    fun toBridgeMap(): Map<String, Any?> = mapOf(
        "id" to id,
        "contentKey" to contentKey,
        "requestIdentifier" to null,
        "title" to title,
        "body" to body,
        "receivedAt" to receivedAt,
        "receivedInForeground" to receivedInForeground,
        "wasOpened" to wasOpened,
        "wasDismissed" to wasDismissed,
        "savedFrom" to savedFrom.label,
        "savedFromShort" to savedFrom.shortLabel,
        "sources" to sources.map { it.label },
        "payloadJSON" to payload,
        "payloadSource" to payloadKind.label,
        "isRawPayload" to (payloadKind != PayloadKind.SDK_OBJECT),
        "widgetUrl" to widgetUrl,
        "observations" to observations.map {
            mapOf(
                "time" to it.time,
                "source" to it.source.label,
                "appState" to it.appState.name.lowercase(Locale.ROOT),
            )
        },
    )

    internal fun toJson(): JSONObject = JSONObject()
        .put("id", id)
        .put("contentKey", contentKey)
        .put("savedFrom", savedFrom.name)
        .put("payload", payload)
        .put("payloadKind", payloadKind.name)
        .putOpt("title", title)
        .putOpt("body", body)
        .put("observations", JSONArray(observations.map {
            JSONObject().put("source", it.source.name).put("time", it.time).put("appState", it.appState.name)
        }))

    companion object {
        // Values of the Netmera push payload (`_nm`): `pt` push type, `act.at` action type.
        private const val PUSH_TYPE_WEB_WIDGET = 14
        private const val ACTION_SHOW_WIDGET = 7

        internal fun fromJson(json: JSONObject): PushHistoryEntry? = runCatching {
            val observationsJson = json.getJSONArray("observations")
            val observations = (0 until observationsJson.length()).map { index ->
                val obs = observationsJson.getJSONObject(index)
                Observation(
                    Source.valueOf(obs.getString("source")),
                    obs.getLong("time"),
                    AppState.valueOf(obs.getString("appState")),
                )
            }
            PushHistoryEntry(
                id = json.getString("id"),
                contentKey = json.getString("contentKey"),
                savedFrom = Source.valueOf(json.getString("savedFrom")),
                payload = json.getString("payload"),
                payloadKind = PayloadKind.valueOf(json.getString("payloadKind")),
                title = json.optStringOrNull("title"),
                body = json.optStringOrNull("body"),
                observations = observations.ifEmpty { return null },
            )
        }.getOrNull()

        /** The Netmera part of a stored payload: the `_nm` value of a message/bundle, or the re-encoded object itself. */
        internal fun netmeraPayload(payload: String): JSONObject? {
            val json = runCatching { JSONObject(payload) }.getOrNull() ?: return null
            return when (val nm = json.opt(PushHistoryStore.KEY_NETMERA_PAYLOAD)) {
                is JSONObject -> nm
                is String -> runCatching { JSONObject(nm) }.getOrNull()
                else -> json
            }
        }
    }
}

/**
 * Persists every push the demo sees, with the hooks that observed it, so history survives relaunches
 * and includes pushes received while the app was in the background or not running.
 *
 * All work runs on one background thread: hooks call in from the main thread (SDK callbacks) and from
 * the method channel (FCM/HMS messages), and the file is never written on the main thread.
 */
object PushHistoryStore {

    internal const val KEY_NETMERA_PAYLOAD = "_nm"

    private const val LOG_TAG = "PushHistory"
    private const val FILE_NAME = "push_history.json"
    private const val MAX_ENTRIES = 300

    /** Receive-type observations of the same content within this window are the same delivery. */
    private const val MERGE_WINDOW_MS = 120_000L

    private val executor = Executors.newSingleThreadExecutor { Thread(it, "push-history") }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val listeners = mutableListOf<() -> Unit>()
    private val gson = Gson()

    private lateinit var file: AtomicFile

    /** Newest first. Only replaced on [executor]. */
    @Volatile
    var entries: List<PushHistoryEntry> = emptyList()
        private set

    /** Call once from `Application.onCreate`, before Netmera is initialized. */
    fun init(context: Context) {
        file = AtomicFile(File(context.filesDir, FILE_NAME))
        runSafely {
            entries = load()
            notifyChange()
        }
    }

    // Called from inside the SDK's push handling: nothing may escape.

    fun recordMessage(data: Map<String, Any?>, source: PushHistoryEntry.Source) {
        try {
            record(source, JSONObject(data).toString(), PushHistoryEntry.PayloadKind.RAW_MESSAGE)
        } catch (t: Throwable) {
            Log.e(LOG_TAG, "${source.label}: could not record", t)
        }
    }

    fun recordCallback(bundle: Bundle?, push: NetmeraPushObject?, source: PushHistoryEntry.Source) {
        try {
            val nm = bundle?.getString(KEY_NETMERA_PAYLOAD)
            when {
                nm != null -> record(
                    source,
                    JSONObject().put(KEY_NETMERA_PAYLOAD, nm).toString(),
                    PushHistoryEntry.PayloadKind.CALLBACK_BUNDLE,
                )
                push != null -> record(source, gson.toJson(push), PushHistoryEntry.PayloadKind.SDK_OBJECT)
                else -> Log.w(LOG_TAG, "${source.label}: no payload to record")
            }
        } catch (t: Throwable) {
            Log.e(LOG_TAG, "${source.label}: could not record", t)
        }
    }

    private fun record(source: PushHistoryEntry.Source, payload: String, kind: PushHistoryEntry.PayloadKind) {
        // Read now: by the time the executor runs, the app may have changed state.
        val observation = PushHistoryEntry.Observation(source, System.currentTimeMillis(), currentAppState())
        runSafely {
            val incoming = makeEntry(payload, kind, observation)
            merge(incoming)?.let { save(it) }
        }
    }

    fun remove(id: String) = update { list -> list.filterNot { it.id == id } }

    fun clear() = update { emptyList() }

    /** [listener] is invoked on the main thread whenever the history changes. */
    fun addListener(listener: () -> Unit) {
        synchronized(listeners) { listeners += listener }
    }

    fun removeListener(listener: () -> Unit) {
        synchronized(listeners) { listeners -= listener }
    }

    private fun update(transform: (List<PushHistoryEntry>) -> List<PushHistoryEntry>) {
        runSafely { save(transform(entries)) }
    }

    /** A failure here must never take the app (and the SDK's push handling) down with it. */
    private fun runSafely(task: () -> Unit) {
        executor.execute {
            try {
                task()
            } catch (t: Throwable) {
                Log.e(LOG_TAG, "Push history task failed", t)
            }
        }
    }

    /** Returns the new list, or `null` when nothing changed. */
    private fun merge(new: PushHistoryEntry): List<PushHistoryEntry>? {
        val list = entries.toMutableList()
        val index = matchIndex(new, list)
        when {
            index >= 0 -> list[index] = combine(list[index], new)
            // Interaction-only: the push was never seen on arrival, so it's not part of the history.
            new.savedFrom.isInteraction -> return null
            else -> list += new
        }
        return list.sortedByDescending { it.receivedAt }.take(MAX_ENTRIES)
    }

    private fun matchIndex(new: PushHistoryEntry, list: List<PushHistoryEntry>): Int {
        val observation = new.observations.first()
        return list.indexOfFirst { existing ->
            when {
                existing.contentKey != new.contentKey -> false
                // Already observed by this hook: a re-send, not the same delivery.
                observation.source in existing.sources -> false
                observation.source.isInteraction -> true
                else -> abs(existing.receivedAt - observation.time) <= MERGE_WINDOW_MS
            }
        }
    }

    private fun combine(existing: PushHistoryEntry, new: PushHistoryEntry): PushHistoryEntry {
        val betterPayload = new.payloadKind.fidelity > existing.payloadKind.fidelity
        return existing.copy(
            payload = if (betterPayload) new.payload else existing.payload,
            payloadKind = if (betterPayload) new.payloadKind else existing.payloadKind,
            title = existing.title ?: new.title,
            body = existing.body ?: new.body,
            observations = (existing.observations + new.observations).sortedBy { it.time },
        )
    }

    private fun makeEntry(
        payload: String,
        kind: PushHistoryEntry.PayloadKind,
        observation: PushHistoryEntry.Observation,
    ): PushHistoryEntry {
        val nm = PushHistoryEntry.netmeraPayload(payload)
        val style = nm?.optJSONObject("ps")
        return PushHistoryEntry(
            id = UUID.randomUUID().toString(),
            contentKey = contentKey(nm, payload),
            savedFrom = observation.source,
            payload = payload,
            payloadKind = kind,
            title = style?.optStringOrNull("ctitle"),
            body = style?.optStringOrNull("ctext"),
            observations = listOf(observation),
        )
    }

    /** `piid`, else `pid` + `sts`, else a payload fingerprint. */
    private fun contentKey(nm: JSONObject?, payload: String): String {
        nm?.optStringOrNull("piid")?.let { return "piid:$it" }
        nm?.optStringOrNull("pid")?.let { return "pid:$it#${nm.optStringOrNull("sts").orEmpty()}" }
        return "fp:${payload.hashCode().toUInt().toString(16)}"
    }

    private fun currentAppState(): PushHistoryEntry.AppState {
        val process = ActivityManager.RunningAppProcessInfo().also(ActivityManager::getMyMemoryState)
        return if (process.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND) {
            PushHistoryEntry.AppState.FOREGROUND
        } else {
            PushHistoryEntry.AppState.BACKGROUND
        }
    }

    private fun load(): List<PushHistoryEntry> {
        if (!file.baseFile.exists()) return emptyList()
        return runCatching {
            val array = JSONArray(String(file.readFully(), Charsets.UTF_8))
            (0 until array.length()).mapNotNull { PushHistoryEntry.fromJson(array.getJSONObject(it)) }
        }.onFailure { Log.e(LOG_TAG, "Could not read push history", it) }.getOrDefault(emptyList())
    }

    private fun save(list: List<PushHistoryEntry>) {
        entries = list
        var stream: FileOutputStream? = null
        try {
            stream = file.startWrite()
            stream.write(JSONArray(list.map { it.toJson() }).toString().toByteArray(Charsets.UTF_8))
            file.finishWrite(stream)
        } catch (e: Exception) {
            stream?.let(file::failWrite)
            Log.e(LOG_TAG, "Could not save push history", e)
        }
        notifyChange()
    }

    private fun notifyChange() {
        mainHandler.post {
            val snapshot = synchronized(listeners) { listeners.toList() }
            snapshot.forEach { it() }
        }
    }
}

private fun JSONObject.optStringOrNull(name: String): String? =
    if (isNull(name)) null else optString(name).takeIf { it.isNotEmpty() }
