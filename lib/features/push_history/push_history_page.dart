import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:netmera_flutter_example/features/inbox/inbox_widgets.dart';
import 'package:netmera_flutter_example/features/push_history/push_history_channel.dart';
import 'package:netmera_flutter_example/ui/app_colors.dart';
import 'package:netmera_flutter_example/ui/app_theme.dart';
import 'package:netmera_flutter_example/ui/feedback.dart';
import 'package:netmera_flutter_example/ui/widgets/list_rows.dart';
import 'package:netmera_flutter_example/ui/widgets/states.dart';
import 'package:netmera_flutter_sdk/Netmera.dart';

/// Lists the pushes saved by the native push history, with the hooks that observed each one.
class PushHistoryPage extends StatefulWidget {
  const PushHistoryPage({super.key});

  @override
  State<PushHistoryPage> createState() => _PushHistoryPageState();
}

class _PushHistoryPageState extends State<PushHistoryPage>
    with WidgetsBindingObserver {
  static const _previewLength = 600;

  final _history = PushHistoryChannel.instance;
  late final StreamSubscription<void> _subscription;
  List<PushHistoryEntry>? _entries;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _subscription = _history.changes.listen((_) => _reload());
    _reload();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _subscription.cancel();
    super.dispose();
  }

  /// Picks up pushes the service extension saved while the app was away.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _reload();
  }

  Future<void> _reload() async {
    final entries = await _history.entries();
    if (mounted) setState(() => _entries = entries);
  }

  Future<void> _confirmClear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear push history?'),
        content: Text(
          'All ${_entries?.length ?? 0} saved pushes will be removed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.destructive),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (confirmed == true) await _history.clear();
  }

  Future<void> _showActions(PushHistoryEntry entry) async {
    final widgetUrl = _history.widgetUrl(entry);
    final actions = <String, VoidCallback>{
      'Copy': () => _copy(entry.payloadJSON),
      'Copy details': () => _copy(_details(entry)),
      if (widgetUrl != null)
        'Show widget': () => Netmera.displayWidgetContent(widgetUrl),
      'Delete': () => _history.remove(entry.id),
    };
    final action = await showDialog<VoidCallback>(
      context: context,
      builder: (context) => SimpleDialog(
        children: [
          for (final MapEntry(:key, :value) in actions.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, value),
              child: Text(key),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context),
            child: const Text(
              'Close',
              style: TextStyle(color: AppColors.mutedText),
            ),
          ),
        ],
      ),
    );
    action?.call();
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    showFeedback('Copied');
  }

  String _details(PushHistoryEntry entry) => [
    'Saved from: ${entry.savedFrom}',
    'Payload from: ${entry.payloadSource}',
    'Key: ${entry.contentKey}',
    if (Platform.isIOS) 'Request ID: ${entry.requestIdentifier ?? '-'}',
    'Observations:',
    for (final o in entry.observations)
      '- ${_formatTime(o.time)} · ${o.source} · app: ${o.appState}',
    'Payload:',
    entry.payloadJSON,
  ].join('\n');

  static String _formatTime(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(time.day)}.${two(time.month)} ${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Push History'),
        actions: [
          IconButton(
            key: const ValueKey('pushHistory.clear'),
            tooltip: 'Clear',
            icon: const Icon(Icons.delete),
            onPressed: entries == null || entries.isEmpty
                ? null
                : _confirmClear,
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: RefreshIndicator(
          onRefresh: _reload,
          child: switch (entries) {
            null => const Center(child: CircularProgressIndicator()),
            [] => ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: const [EmptyState(title: 'No pushes recorded yet.')],
            ),
            _ => ListView.builder(
              key: const ValueKey('pushHistory.list'),
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: entries.length,
              itemBuilder: (context, index) => _row(entries[index]),
            ),
          },
        ),
      ),
    );
  }

  Widget _row(PushHistoryEntry entry) {
    final state = entry.receivedInForeground ? 'Foreground' : 'Background';
    final opened =
        '${entry.wasOpened ? ' · Opened' : ''}${entry.wasDismissed ? ' · Dismissed' : ''}';
    final text = [entry.title, entry.body].whereType<String>().join(' — ');
    final preview = entry.payloadJSON.length > _previewLength
        ? '${entry.payloadJSON.substring(0, _previewLength)}…'
        : entry.payloadJSON;
    final payloadNote = entry.isRawPayload
        ? 'payload: raw (${entry.payloadSource})'
        : 'payload: SDK re-encoded — raw payload not captured';

    return Dismissible(
      key: ValueKey(entry.id),
      direction: DismissDirection.endToStart,
      background: const SwipeBackground(
        color: AppColors.destructive,
        alignment: Alignment.centerRight,
        icon: Icons.delete,
      ),
      onDismissed: (_) {
        setState(
          () => _entries = [...?_entries]..removeWhere((e) => e.id == entry.id),
        );
        _history.remove(entry.id);
      },
      child: Material(
        color: AppColors.surface,
        child: InkWell(
          onTap: () => _showActions(entry),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '[$state$opened] ${_formatTime(entry.receivedAt)}'
                            '${text.isEmpty ? '' : '\n$text'}',
                            style: AppTextStyles.rowTitle.copyWith(
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'via: ${entry.sources.join(', ')}\n$payloadNote\n$preview',
                            style: AppTextStyles.mono.copyWith(
                              color: AppColors.mutedText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    _SourceBadge(entry.savedFromShort),
                  ],
                ),
              ),
              const InsetDivider(),
            ],
          ),
        ),
      ),
    );
  }
}

class _SourceBadge extends StatelessWidget {
  const _SourceBadge(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.primary,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}
