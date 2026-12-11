import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:netmera_flutter_example/utils/log_utils.dart';
import 'package:netmera_flutter_sdk/NetmeraPushAction.dart';
import 'package:netmera_flutter_sdk/NetmeraPushObject.dart';

class PushHistoryObservation {
  PushHistoryObservation.fromMap(Map<dynamic, dynamic> map)
    : time = DateTime.fromMillisecondsSinceEpoch(map['time'] as int),
      source = map['source'] as String,
      appState = map['appState'] as String;

  final DateTime time;
  final String source;
  final String appState;
}

/// One push from the native (iOS) `PushHistoryStore`.
class PushHistoryEntry {
  PushHistoryEntry.fromMap(Map<dynamic, dynamic> map)
    : id = map['id'] as String,
      contentKey = map['contentKey'] as String,
      requestIdentifier = map['requestIdentifier'] as String?,
      title = map['title'] as String?,
      body = map['body'] as String?,
      receivedAt = DateTime.fromMillisecondsSinceEpoch(
        map['receivedAt'] as int,
      ),
      receivedInForeground = map['receivedInForeground'] as bool,
      wasOpened = map['wasOpened'] as bool,
      savedFrom = map['savedFrom'] as String,
      savedFromShort = map['savedFromShort'] as String,
      sources = List<String>.from(map['sources'] as List),
      payloadJSON = map['payloadJSON'] as String,
      payloadSource = map['payloadSource'] as String,
      isRawPayload = map['isRawPayload'] as bool,
      observations = (map['observations'] as List)
          .map((o) => PushHistoryObservation.fromMap(o as Map))
          .toList();

  final String id;
  final String contentKey;
  final String? requestIdentifier;
  final String? title;
  final String? body;
  final DateTime receivedAt;
  final bool receivedInForeground;
  final bool wasOpened;
  final String savedFrom;
  final String savedFromShort;
  final List<String> sources;
  final String payloadJSON;
  final String payloadSource;
  final bool isRawPayload;
  final List<PushHistoryObservation> observations;
}

/// Dart side of the iOS push history (`PushHistoryBridge.swift`).
class PushHistoryChannel {
  PushHistoryChannel._() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') _changes.add(null);
    });
  }

  static final PushHistoryChannel instance = PushHistoryChannel._();

  final _channel = const MethodChannel('netmera_demo/push_history');
  final _changes = StreamController<void>.broadcast();

  /// SDK push objects seen in this session (keyed by entry id and content key),
  /// so "Show widget" keeps working. Not persisted: they can't be rebuilt from
  /// the stored payload.
  final _sessionPushes = <String, NetmeraPushObject>{};

  /// Fires after the native history changed.
  Stream<void> get changes => _changes.stream;

  /// Newest first.
  Future<List<PushHistoryEntry>> entries() async {
    final list =
        await _channel.invokeListMethod<Map<dynamic, dynamic>>('entries') ?? [];
    return list.map(PushHistoryEntry.fromMap).toList();
  }

  Future<void> recordDidReceive(NetmeraPushObject push) =>
      _recordSdkPush(push, 'sdkDidReceive');

  Future<void> recordDidOpen(NetmeraPushObject push) =>
      _recordSdkPush(push, 'sdkDidOpen');

  Future<void> remove(String id) async {
    _sessionPushes.remove(id);
    await _channel.invokeMethod('remove', {'id': id});
  }

  Future<void> clear() async {
    _sessionPushes.clear();
    await _channel.invokeMethod('clear');
  }

  /// Widget URL of the SDK push received in this session for [entry], if it is a widget push.
  String? widgetUrl(PushHistoryEntry entry) {
    final push = _sessionPushes[entry.id] ?? _sessionPushes[entry.contentKey];
    if (push == null) return null;
    final isWidget =
        push.pushType == NetmeraPushType.widget ||
        push.pushAction?.actionType == NetmeraPushActionType.showWidget;
    return isWidget ? push.pushAction?.url : null;
  }

  Future<void> _recordSdkPush(NetmeraPushObject push, String source) async {
    final Map<String, dynamic>? saved;
    // Called unawaited from the push callbacks, so nothing may escape.
    try {
      final payloadJSON = jsonEncode(
        mapPushObject(push),
        toEncodable: (value) => value.toString(),
      );
      saved = await _channel.invokeMapMethod<String, dynamic>('recordSdkPush', {
        'payloadJSON': payloadJSON,
        'source': source,
      });
    } on Object catch (error) {
      debugPrint('PushHistory.recordSdkPush failed: $error');
      return;
    }
    if (saved == null) return;
    _sessionPushes[saved['id'] as String] = push;
    _sessionPushes[saved['contentKey'] as String] = push;
  }
}
