import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:netmera_flutter_example/ui/app_colors.dart';
import 'package:netmera_flutter_example/ui/app_theme.dart';
import 'package:netmera_flutter_example/ui/feedback.dart';
import 'package:netmera_flutter_example/utils/category_channel_utils.dart';
import 'package:netmera_flutter_sdk/Netmera.dart';
import 'package:netmera_flutter_sdk/NetmeraRemoteConfig.dart';

/// One entry per public getter on [NetmeraRemoteConfig], named after the type it returns.
enum ValueType {
  string('String', 'getString'),
  boolean('Boolean', 'getBoolean'),
  number('Number', 'getNumber'),
  integer('Integer', 'getInteger'),
  object('Object (nested config)', 'getObject'),
  array('Array', 'getArray'),
  any('Any (untyped)', 'getValue');

  const ValueType(this.title, this.getter);
  final String title;
  final String getter;
}

const _emptyState =
    'Netmera.getRemoteConfig() returned null.\n\n'
    'Nothing is cached yet, or the SDK is not operating (not initialized, on hold or killed).\n'
    'The SDK fetches on its own once session init reports a config version; '
    'an app with no variables (version 0) is never fetched.\n'
    'Tap "Force Fetch" to fetch from the network anyway.';

const _lookupHint =
    'Each type maps to one getter on NetmeraRemoteConfig. '
    'A typed getter returns null for a missing key, a mismatched type and a JSON null alike; '
    'has() is used here to tell which one it was. '
    'Number accepts any number, Integer only whole numbers an int holds exactly '
    '(42.0 counts, 2.5 does not), and Any returns the value as it is.';

/// Name of the type a value from getValue() came back as.
String typeName(Object? value) => switch (value) {
  null => 'null',
  List() => 'Array',
  Map() => 'Object',
  String() => 'String',
  bool() => 'Boolean',
  int() => 'Integer',
  double() => 'Number',
  _ => value.runtimeType.toString(),
};

/// Indented JSON with sorted keys.
String prettyPrint(NetmeraRemoteConfig config) {
  if (config.isEmpty) return '{ }\n\n// Config is empty.';
  return const JsonEncoder.withIndent(
    '  ',
  ).convert({for (final key in config.keys) key: config.getValue(key)});
}

String statusOf(NetmeraRemoteConfig? config) {
  if (config == null) return 'No cached config';
  final keyCount = config.keys.length;
  return 'Version ${config.version} · $keyCount key${keyCount == 1 ? '' : 's'}';
}

/// The value [type]'s getter returns for [key], as text, or `null` when the getter returns null.
String? valueFor(String key, ValueType type, NetmeraRemoteConfig config) {
  switch (type) {
    case ValueType.string:
      return config.getString(key);
    case ValueType.boolean:
      return config.getBoolean(key)?.toString();
    case ValueType.number:
      return config.getNumber(key)?.toString();
    case ValueType.integer:
      return config.getInteger(key)?.toString();
    case ValueType.object:
      final value = config.getObject(key);
      return value == null ? null : jsonEncode(value);
    case ValueType.array:
      final value = config.getArray(key);
      return value == null ? null : jsonEncode(value);
    case ValueType.any:
      final value = config.getValue(key);
      if (value == null) return null;
      final text = value is Map || value is List ? jsonEncode(value) : '$value';
      return '$text (${typeName(value)})';
  }
}

String _timeNow() {
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(now.hour)}:${two(now.minute)}:${two(now.second)}';
}

/// Test surface for the public remote config APIs, the same screen as the native demos:
/// - Netmera.getRemoteConfig() - rendered as pretty JSON (the cache, no network), with the version
///   and key count in the status line.
/// - Netmera.fetchRemoteConfig() - the "Force Fetch" button, always hits the network.
/// - Netmera.addRemoteConfigUpdateListener() - subscribed while the screen is shown.
/// - every getter on NetmeraRemoteConfig - the "Read a value" section.
class RemoteConfigPage extends StatefulWidget {
  const RemoteConfigPage({super.key});

  @override
  State<RemoteConfigPage> createState() => _RemoteConfigPageState();
}

class _RemoteConfigPageState extends State<RemoteConfigPage> {
  final _key = TextEditingController();
  final _configScroll = ScrollController();
  StreamSubscription<NetmeraRemoteConfig>? _subscription;

  NetmeraRemoteConfig? _config;
  bool _loaded = false;
  bool _fetching = false;
  ValueType _valueType = ValueType.string;
  String _valueResult = '';
  String _updateLog = 'Update listener: waiting…';

  @override
  void initState() {
    super.initState();
    // Subscribe first, then read the cache, so an update in between is not missed.
    _subscription = Netmera.addRemoteConfigUpdateListener((updated) {
      _show(updated);
      setState(() {
        _updateLog =
            'Update listener fired → v${updated.version} at ${_timeNow()}';
      });
      showFeedback('Update listener fired → v${updated.version}');
    });
    _reloadFromCache();
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _key.dispose();
    _configScroll.dispose();
    super.dispose();
  }

  void _show(NetmeraRemoteConfig? config) {
    if (!mounted) return;
    setState(() {
      _config = config;
      _loaded = true;
    });
    if (_configScroll.hasClients) _configScroll.jumpTo(0);
  }

  Future<NetmeraRemoteConfig?> _reloadFromCache() async {
    final cached = await Netmera.getRemoteConfig();
    _show(cached);
    return cached;
  }

  /// Netmera.getRemoteConfig() - reads the local cache without hitting the network.
  Future<void> _getConfig() async {
    final cached = await _reloadFromCache();
    if (cached != null) {
      showFeedback(
        'Cached config v${cached.version}',
        style: FeedbackStyle.success,
      );
    } else {
      showFeedback('getRemoteConfig() returned null');
    }
  }

  /// Netmera.fetchRemoteConfig() - forces a network fetch, bypassing the cache.
  Future<void> _fetch() async {
    setState(() => _fetching = true);
    showFeedback('Fetching remote config…');
    try {
      final fetched = await Netmera.fetchRemoteConfig();
      _show(fetched);
      showFeedback(
        'Fetched config v${fetched.version}',
        style: FeedbackStyle.success,
      );
    } catch (error) {
      if (!mounted) return;
      final reason = NetmeraRemoteConfigErrorReason.fromError(error);
      final title = reason == null
          ? 'Fetch failed'
          : 'Fetch failed (${reason.name})';
      showFeedback(
        '$title: ${errorMessage(error)}',
        style: FeedbackStyle.error,
      );
    } finally {
      if (mounted) setState(() => _fetching = false);
    }
  }

  Future<void> _getValue() async {
    final key = _key.text.trim();
    if (key.isEmpty) {
      setState(() => _valueResult = 'Enter a config key first');
      return;
    }

    // Reading may kick a background refresh, so keep the local copy in sync.
    final current = _config ?? await _reloadFromCache();
    if (!mounted) return;
    if (current == null) {
      setState(
        () => _valueResult = 'No config available yet — tap Force Fetch',
      );
      return;
    }

    final value = valueFor(key, _valueType, current);
    setState(() {
      if (value != null) {
        _valueResult = '${_valueType.getter} · $key\n$value';
      } else if (current.has(key)) {
        // The key is there: the value is a JSON null or of another type.
        _valueResult =
            '“$key” exists, but ${_valueType.getter} returned null (other type or null)';
      } else {
        _valueResult =
            'No “$key” key in the config\n\nAvailable keys: [${current.keys.join(', ')}]';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final config = _config;
    final hasKeys = config != null && !config.isEmpty;
    // A Column rather than a lazy ListView: the page is short, and every part of it stays built.
    return SingleChildScrollView(
      key: const ValueKey('remoteConfig.screen'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  key: const ValueKey('remoteConfig.getConfig'),
                  onPressed: _fetching ? null : _getConfig,
                  child: const Text('Get Config'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton(
                  key: const ValueKey('remoteConfig.fetch'),
                  onPressed: _fetching ? null : _fetch,
                  child: Text(_fetching ? 'Fetching…' : 'Force Fetch'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            _loaded ? statusOf(config) : '',
            key: const ValueKey('remoteConfig.status'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 12),
          // Fixed height, scrolls on its own: a long config must not push the lookup section away.
          Container(
            height: 300,
            decoration: BoxDecoration(
              color: AppColors.groupedBackground,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.divider),
            ),
            child: SingleChildScrollView(
              controller: _configScroll,
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                _loaded
                    ? (config == null ? _emptyState : prettyPrint(config))
                    : '',
                key: const ValueKey('remoteConfig.configText'),
                style: AppTextStyles.mono.copyWith(fontSize: 12),
              ),
            ),
          ),
          const SizedBox(height: 20),
          const Divider(),
          const SizedBox(height: 20),
          const Text(
            'Read a value',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('remoteConfig.keyField'),
                  controller: _key,
                  autocorrect: false,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _getValue(),
                  decoration: const InputDecoration(hintText: 'Config key'),
                ),
              ),
              const SizedBox(width: 8),
              // Titled with the type getValue returns for each key, so it is clear which getter
              // should succeed.
              PopupMenuButton<String>(
                key: const ValueKey('remoteConfig.keysButton'),
                tooltip: 'Config keys',
                enabled: hasKeys,
                onSelected: (key) => setState(() => _key.text = key),
                itemBuilder: (_) => [
                  for (final key in config?.keys ?? const <String>[])
                    PopupMenuItem(
                      key: ValueKey('remoteConfig.key.$key'),
                      value: key,
                      child: Text('$key · ${typeName(config?.getValue(key))}'),
                    ),
                ],
                icon: const Icon(Icons.list),
              ),
            ],
          ),
          const SizedBox(height: 8),
          PopupMenuButton<ValueType>(
            key: const ValueKey('remoteConfig.typeButton'),
            tooltip: 'Value type',
            initialValue: _valueType,
            onSelected: (type) => setState(() => _valueType = type),
            itemBuilder: (_) => [
              for (final type in ValueType.values)
                CheckedPopupMenuItem(
                  key: ValueKey('remoteConfig.type.${type.name}'),
                  value: type,
                  checked: type == _valueType,
                  child: Text(type.title),
                ),
            ],
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: AppColors.groupedBackground,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _valueType.title,
                      key: const ValueKey('remoteConfig.typeTitle'),
                      style: const TextStyle(fontSize: 16),
                    ),
                  ),
                  const Icon(Icons.expand_more, color: AppColors.mutedText),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          ElevatedButton(
            key: const ValueKey('remoteConfig.getValue'),
            onPressed: _getValue,
            child: const Text('Get Value'),
          ),
          const SizedBox(height: 12),
          Container(
            constraints: const BoxConstraints(minHeight: 80),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.groupedBackground,
              borderRadius: BorderRadius.circular(10),
            ),
            child: SelectableText(
              _valueResult,
              key: const ValueKey('remoteConfig.valueResult'),
              style: AppTextStyles.mono.copyWith(fontSize: 12),
            ),
          ),
          const SizedBox(height: 16),
          const Text(_lookupHint, style: AppTextStyles.caption),
          const SizedBox(height: 16),
          Text(
            _updateLog,
            key: const ValueKey('remoteConfig.updateLog'),
            style: const TextStyle(fontSize: 12, fontStyle: FontStyle.italic),
          ),
        ],
      ),
    );
  }
}
