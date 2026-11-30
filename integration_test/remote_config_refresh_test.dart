import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:netmera_flutter_sdk/Netmera.dart';
import 'package:netmera_flutter_sdk/NetmeraUser.dart';

import 'support/app_driver.dart';
import 'support/remote_config_push.dart';
import 'support/stub_client.dart';

const _path = 'remote-config/variables';
const _identify = 'user/update-identify';
const _waiting = 'Update listener: waiting…';
const _retryInterval = Duration(seconds: 60);

// No version: the SDK rejects the response as invalid.
const _brokenResponse = {
  'config': {'title': 'Broken'},
};

// The iOS simulator does not hand content-available pushes to the app.
final _skipSilentPush = Platform.isIOS;

Map<String, Object?> _response(int version, {String title = 'Hello'}) => {
  'version': version,
  'config': {'title': title, 'limit': 42},
};

String _text(WidgetTester tester, String key) =>
    switch (tester.widget(find.byKey(ValueKey(key)))) {
      Text(:final data) => data ?? '',
      SelectableText(:final data) => data ?? '',
      final widget => throw StateError('$key is a ${widget.runtimeType}'),
    };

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

// The app keeps its process and cache between the tests of this file, so each
// test caches its own version first.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final stub = StubClient();
  tearDownAll(stub.close);
  setUp(stub.reset);

  Future<void> cache(int version) async {
    await stub.stubResponse(_path, _response(version));
    await Netmera.fetchRemoteConfig();
  }

  Future<void> openRemoteConfig(WidgetTester tester, int cachedVersion) async {
    await launchApp(tester);
    await cache(cachedVersion);
    await openMenu(tester, ['home.menu.remoteConfig']);
    await _waitForText(
      tester,
      'remoteConfig.status',
      equals('Version $cachedVersion · 2 keys'),
    );
  }

  Future<void> getConfig(WidgetTester tester, int version) async {
    await tapKey(tester, 'remoteConfig.getConfig');
    await pumpUntilFound(tester, find.text('Cached config v$version'));
  }

  Future<void> identify(String userId) async {
    final after = await stub.requestCount();
    Netmera.identifyUser(NetmeraUser()..setUserId(userId));
    await stub.waitForRequest(_identify, after: after);
  }

  testWidgets('A failed Force Fetch keeps the cached config', (tester) async {
    await openRemoteConfig(tester, 10);
    await stub.stubResponse(_path, _brokenResponse);

    await tapKey(tester, 'remoteConfig.fetch');

    await pumpUntilFound(
      tester,
      find.textContaining('Fetch failed (invalidResponse)'),
      timeout: const Duration(seconds: 30),
    );
    await getConfig(tester, 10);
    expect(_text(tester, 'remoteConfig.status'), 'Version 10 · 2 keys');
  });

  testWidgets('Identifying the same user again fetches nothing', (
    tester,
  ) async {
    final userId =
        'remote-config-user-${DateTime.now().microsecondsSinceEpoch}';
    await stub.stubResponse(_identify, {'uid': userId});
    await stub.stubResponse(_path, _response(20));
    await launchApp(tester);
    final beforeIdentify = await stub.requestCount();
    await identify(userId);
    await stub.waitForRequest(_path, after: beforeIdentify);
    await stub.expectNoRequest(_path, after: await stub.requestCount());

    final after = await stub.requestCount();
    await identify(userId);

    await stub.expectNoRequest(_path, after: after);
  });

  testWidgets('An identify response without uid keeps the config', (
    tester,
  ) async {
    final userId =
        'remote-config-user-${DateTime.now().microsecondsSinceEpoch}';
    await stub.stubResponse(_identify, {'uid': userId});
    await stub.stubResponse(_path, _response(29));
    await launchApp(tester);
    final beforeIdentify = await stub.requestCount();
    await identify(userId);
    await stub.waitForRequest(_path, after: beforeIdentify);
    await stub.clearResponses();
    await cache(30);
    await openMenu(tester, ['home.menu.remoteConfig']);
    await _waitForText(
      tester,
      'remoteConfig.status',
      equals('Version 30 · 2 keys'),
    );

    final after = await stub.requestCount();
    await identify(
      'remote-config-no-uid-${DateTime.now().microsecondsSinceEpoch}',
    );

    await stub.expectNoRequest(_path, after: after);
    await getConfig(tester, 30);
    expect(_text(tester, 'remoteConfig.updateLog'), _waiting);
  });

  testWidgets(
    'A push announcing a newer version refetches and fires the update listener',
    (tester) async {
      await openRemoteConfig(tester, 40);
      await stub.stubResponse(_path, _response(41, title: 'After push'));
      final after = await stub.requestCount();

      deliverRemoteConfigPush(41);

      await stub.waitForRequest(_path, after: after);
      await _waitForText(
        tester,
        'remoteConfig.updateLog',
        startsWith('Update listener fired → v41 '),
      );
      expect(_text(tester, 'remoteConfig.configText'), contains('After push'));
    },
    skip: _skipSilentPush,
  );

  testWidgets('A push announcing the cached version fetches nothing', (
    tester,
  ) async {
    await openRemoteConfig(tester, 50);
    final after = await stub.requestCount();

    deliverRemoteConfigPush(50);

    await stub.expectNoRequest(_path, after: after);
    // Control: the same path fetches for a newer version, so the push arrived.
    deliverRemoteConfigPush(51);
    await stub.waitForRequest(_path, after: after);
  }, skip: _skipSilentPush);

  testWidgets('A remote config push without a version refetches', (
    tester,
  ) async {
    await openRemoteConfig(tester, 60);
    await stub.stubResponse(_path, _response(61, title: 'Unversioned push'));
    final after = await stub.requestCount();

    deliverRemoteConfigPush(null);

    await stub.waitForRequest(_path, after: after);
    await _waitForText(
      tester,
      'remoteConfig.configText',
      contains('Unversioned push'),
    );
  }, skip: _skipSilentPush);

  testWidgets(
    'A refetch returning the cached version does not fire the update listener',
    (tester) async {
      await openRemoteConfig(tester, 70);
      final after = await stub.requestCount();

      deliverRemoteConfigPush(71);

      await stub.waitForRequest(_path, after: after);
      await stub.expectNoRequest(_path, after: await stub.requestCount());
      await getConfig(tester, 70);
      expect(_text(tester, 'remoteConfig.updateLog'), _waiting);
    },
    skip: _skipSilentPush,
  );

  testWidgets(
    'After a failed announced refetch a read retries only after the retry interval',
    (tester) async {
      await openRemoteConfig(tester, 80);
      await stub.stubResponse(_path, _brokenResponse);
      var after = await stub.requestCount();
      deliverRemoteConfigPush(81);
      await stub.waitForRequest(_path, after: after);
      after = await stub.requestCount();

      await getConfig(tester, 80);

      await stub.expectNoRequest(_path, after: after);

      await stub.stubResponse(_path, _response(81, title: 'Retried value'));
      await pumpFor(tester, _retryInterval);
      after = await stub.requestCount();
      // The update toast may replace this read's toast at once, so the fetch is
      // what is awaited.
      await tapKey(tester, 'remoteConfig.getConfig');

      await stub.waitForRequest(_path, after: after);
      await _waitForText(
        tester,
        'remoteConfig.updateLog',
        startsWith('Update listener fired → v81 '),
      );
      expect(
        _text(tester, 'remoteConfig.configText'),
        contains('Retried value'),
      );
    },
    skip: _skipSilentPush,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  testWidgets(
    'Pushes arriving during a refresh share its single request',
    (tester) async {
      await openRemoteConfig(tester, 90);
      // Long enough for the second push to be handled while the first refresh
      // awaits its response.
      await stub.stubResponse(
        _path,
        _response(91, title: 'Deduplicated'),
        delay: const Duration(seconds: 20),
      );
      final after = await stub.requestCount();

      deliverRemoteConfigPush(91);
      await stub.waitForRequest(_path, after: after);
      final afterFirst = await stub.requestCount();
      // Unversioned, so the push fetches again if it is handled after the
      // refresh instead of sharing it. Its arrival itself cannot be observed.
      deliverRemoteConfigPush(null);

      await _waitForText(
        tester,
        'remoteConfig.updateLog',
        startsWith('Update listener fired → v91 '),
        timeout: const Duration(seconds: 40),
      );
      expect(
        _text(tester, 'remoteConfig.configText'),
        contains('Deduplicated'),
      );
      await stub.expectNoRequest(_path, after: afterFirst);
    },
    skip: _skipSilentPush,
  );

  testWidgets('With data transfer disabled Force Fetch still fetches', (
    tester,
  ) async {
    addTearDown(Netmera.startDataTransfer);
    await launchApp(tester);
    await cache(100);
    await openMenu(tester, ['home.menu.core', 'core.menu.disableData']);
    await backToHome(tester);
    await openMenu(tester, ['home.menu.remoteConfig']);
    await stub.stubResponse(_path, _response(101, title: 'Data off value'));
    final after = await stub.requestCount();

    await tapKey(tester, 'remoteConfig.fetch');

    await stub.waitForRequest(_path, after: after);
    await _waitForText(
      tester,
      'remoteConfig.configText',
      contains('Data off value'),
    );
  });
}
