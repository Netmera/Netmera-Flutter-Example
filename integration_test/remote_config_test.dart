import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:netmera_flutter_sdk/Netmera.dart';
import 'package:netmera_flutter_sdk/NetmeraUser.dart';

import 'support/app_driver.dart';
import 'support/stub_client.dart';

const _path = 'remote-config/variables';
const _waiting = 'Update listener: waiting…';

/// A `remote-config/variables` response with one variable of each JSON type.
Map<String, Object?> _response(int version) => {
  'version': version,
  'config': {
    'title': 'Hello',
    'enabled': true,
    'limit': 42,
    'ratio': 2.5,
    'paywall': {'plan': 'pro', 'trial': 7},
    'tags': ['a', 'b'],
    'empty': null,
  },
};

String _text(WidgetTester tester, String key) =>
    switch (tester.widget(find.byKey(ValueKey(key)))) {
      Text(:final data) => data ?? '',
      SelectableText(:final data) => data ?? '',
      final widget => throw StateError('$key is a ${widget.runtimeType}'),
    };

/// Pumps until the text of the widget with [key] matches [matcher].
Future<void> _waitForText(
  WidgetTester tester,
  String key,
  Matcher matcher, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await pumpFor(tester, const Duration(milliseconds: 250));
    if (matcher.matches(_text(tester, key), {})) return;
  }
  expect(_text(tester, key), matcher, reason: 'text of $key');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final stub = StubClient();
  tearDownAll(stub.close);
  setUp(stub.reset);

  Future<void> openRemoteConfig(WidgetTester tester) async {
    await launchApp(tester);
    await openMenu(tester, ['home.menu.remoteConfig']);
    await pumpUntilFound(
      tester,
      find.byKey(const ValueKey('remoteConfig.status')),
    );
  }

  /// Caches the config of [version] through the SDK, before the screen opens.
  Future<void> cache(int version) async {
    await stub.stubResponse(_path, _response(version));
    await Netmera.fetchRemoteConfig();
  }

  testWidgets('Force Fetch requests the config and shows it', (tester) async {
    await stub.stubResponse(_path, _response(3));
    await openRemoteConfig(tester);

    final after = await stub.requestCount();
    await tapKey(tester, 'remoteConfig.fetch');

    await stub.waitForRequest(_path, after: after);
    await _waitForText(
      tester,
      'remoteConfig.status',
      equals('Version 3 · 7 keys'),
    );
    final config = _text(tester, 'remoteConfig.configText');
    expect(config, contains('"title": "Hello"'));
    expect(config, contains('"ratio": 2.5'));
    expect(config, contains('"empty": null'));
    // The keys are listed in alphabetical order.
    expect(config.indexOf('"empty"'), lessThan(config.indexOf('"title"')));
    // An explicit fetch never reaches the update listener.
    await pumpFor(tester, const Duration(seconds: 2));
    expect(_text(tester, 'remoteConfig.updateLog'), _waiting);
  });

  testWidgets('Get Config reads the cache without a request', (tester) async {
    await cache(4);
    await openRemoteConfig(tester);
    await _waitForText(
      tester,
      'remoteConfig.status',
      equals('Version 4 · 7 keys'),
    );

    final after = await stub.requestCount();
    await tapKey(tester, 'remoteConfig.getConfig');

    await pumpUntilFound(tester, find.text('Cached config v4'));
    await stub.expectNoRequest(_path, after: after);
  });

  testWidgets('Get Value reads a key with the getter of the chosen type', (
    tester,
  ) async {
    await cache(5);
    await openRemoteConfig(tester);
    await _waitForText(tester, 'remoteConfig.status', startsWith('Version 5'));

    Future<String> read(String key, String type) async {
      await enterText(tester, 'remoteConfig.keyField', key);
      await tapKey(tester, 'remoteConfig.typeButton');
      await tapKey(tester, 'remoteConfig.type.$type');
      await tapKey(tester, 'remoteConfig.getValue');
      return _text(tester, 'remoteConfig.valueResult');
    }

    expect(await read('title', 'string'), 'getString · title\nHello');
    expect(await read('enabled', 'boolean'), 'getBoolean · enabled\ntrue');
    expect(await read('ratio', 'number'), 'getNumber · ratio\n2.5');
    expect(await read('limit', 'integer'), 'getInteger · limit\n42');
    expect(
      await read('paywall', 'object'),
      'getObject · paywall\n{"plan":"pro","trial":7}',
    );
    expect(await read('tags', 'array'), 'getArray · tags\n["a","b"]');
    expect(await read('limit', 'any'), 'getValue · limit\n42 (Integer)');

    // Getters are strict: no conversion between types.
    expect(
      await read('ratio', 'integer'),
      '“ratio” exists, but getInteger returned null (other type or null)',
    );
    expect(
      await read('limit', 'string'),
      '“limit” exists, but getString returned null (other type or null)',
    );
    expect(
      await read('empty', 'any'),
      '“empty” exists, but getValue returned null (other type or null)',
    );
    expect(
      await read('missing', 'string'),
      startsWith('No “missing” key in the config'),
    );
  });

  testWidgets('The keys menu fills in a config key', (tester) async {
    await cache(5);
    await openRemoteConfig(tester);
    await _waitForText(tester, 'remoteConfig.status', startsWith('Version 5'));

    await tapKey(tester, 'remoteConfig.keysButton');
    await pumpUntilFound(tester, find.text('tags · Array'));
    await tapKey(tester, 'remoteConfig.key.tags');

    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('remoteConfig.keyField')),
    );
    expect(field.controller!.text, 'tags');
  });

  testWidgets('Force Fetch reports a failed request', (tester) async {
    await stub.stubStatus(_path, status: HttpStatus.internalServerError);
    await openRemoteConfig(tester);

    await tapKey(tester, 'remoteConfig.fetch');

    await pumpUntilFound(
      tester,
      find.textContaining('Fetch failed (request)'),
      timeout: const Duration(seconds: 30),
    );
  });

  testWidgets('Force Fetch reports a response without a config', (
    tester,
  ) async {
    await stub.stubResponse(_path, {'version': 8});
    await openRemoteConfig(tester);

    await tapKey(tester, 'remoteConfig.fetch');

    await pumpUntilFound(
      tester,
      find.textContaining('Fetch failed (invalidResponse)'),
      timeout: const Duration(seconds: 30),
    );
  });

  // The backend answers identify with the device's user id (`uid`); a
  // different one is a user switch, after which the SDK refetches on its own.
  testWidgets('A user switch refetches and fires the update listener', (
    tester,
  ) async {
    await cache(6);
    await openRemoteConfig(tester);
    await _waitForText(tester, 'remoteConfig.status', startsWith('Version 6'));

    await stub.stubResponse(_path, _response(7));
    await stub.stubResponse('user/update-identify', {
      'uid': 'remote-config-user-${DateTime.now().microsecondsSinceEpoch}',
    });
    final after = await stub.requestCount();
    Netmera.identifyUser(NetmeraUser()..setUserId('remote-config-user'));

    await stub.waitForRequest('user/update-identify', after: after);
    await stub.waitForRequest(_path, after: after);
    await _waitForText(
      tester,
      'remoteConfig.updateLog',
      startsWith('Update listener fired → v7'),
    );
    expect(_text(tester, 'remoteConfig.status'), 'Version 7 · 7 keys');
  });
}
