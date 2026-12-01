@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../integration_test/support/stub_client.dart';
import 'support/app_device.dart';

const _sessionInit = 'session/init';
const _anyRequest = '/';

/// tool/run_integration_tests.sh runs a second stub server on this port.
const _pushedHostPort = 8090;
const _pushedHostUrl = 'http://127.0.0.1:$_pushedHostPort';

/// Nothing listens here until the test starts its own server on it.
const _unreachableHostPort = 8091;
const _unreachableHostUrl = 'http://127.0.0.1:$_unreachableHostPort';

const _settle = Duration(seconds: 5);

const _ignoredLog =
    'Base url from config ignored, host 127.0.0.1. '
    'Reason :: carries credentials, a query or a fragment';

void main() {
  final device = AppDevice.fromEnvironment();
  final appHost = StubClient();
  final pushedHost = StubClient(port: _pushedHostPort);

  setUp(() async {
    await device.kill();
    await appHost.reset();
    await pushedHost.reset();
    await device.installClean();
  });
  tearDownAll(() async {
    await device.kill();
    appHost.close();
    pushedHost.close();
  });

  /// Fresh install whose first config pushes [url]; returns once the launch
  /// traffic has settled.
  Future<void> launchPushingUrl(
    String url, {
    Map<String, Object?> cfg = const {},
  }) async {
    await appHost.stubResponse(_sessionInit, {
      'cfg': {'v': 2, 'url': url, ...cfg},
    });
    await device.launch();
    await appHost.waitForRequest(_sessionInit);
    await Future<void>.delayed(_settle);
  }

  /// Relaunches and waits for the session/init on [host].
  Future<RecordedRequest> relaunchOn(StubClient host) async {
    await device.kill();
    final after = await host.requestCount();
    await device.launch();
    return host.waitForRequest(_sessionInit, after: after);
  }

  /// Messages of the `baseUrl` log events (`n:log`, `ea: baseUrl`).
  Future<List<String>> baseUrlLogMessages() async => [
    for (final event in await appHost.events())
      if (event['code'] == 'n:log' && eventAttributes(event)['ea'] == 'baseUrl')
        '${eventAttributes(event)['eb']}',
  ];

  test(
    'A pushed URL is used by later requests and by the next launch',
    () async {
      // A short session expiry makes the same launch send another
      // session/init after a background stay.
      await launchPushingUrl(_pushedHostUrl, cfg: {'sei': 1});
      final appHostAfter = await appHost.requestCount();

      await device.sendToBackground();
      await Future<void>.delayed(const Duration(seconds: 4));
      await device.bringToForeground();
      await pushedHost.waitForRequest(_sessionInit);

      await relaunchOn(pushedHost);
      await appHost.expectNoRequest(_anyRequest, after: appHostAfter);
    },
  );

  test(
    'A later config without a valid URL keeps the pushed host',
    () async {
      await launchPushingUrl(_pushedHostUrl);
      final appHostAfter = await appHost.requestCount();

      for (final (version, url) in [(3, null), (4, ''), (5, 'not a url')]) {
        await pushedHost.stubResponse(_sessionInit, {
          'cfg': {'v': version, 'url': ?url},
        });
        await relaunchOn(pushedHost);
        await Future<void>.delayed(_settle);

        await pushedHost.stubResponse(_sessionInit, {});
        final sessionInit = await relaunchOn(pushedHost);
        expect(
          (version, (sessionInit.jsonBody as Map<String, dynamic>)['cfgV']),
          (version, version),
        );
      }
      await appHost.expectNoRequest(
        _anyRequest,
        after: appHostAfter,
        window: Duration.zero,
      );
    },
    timeout: const Timeout(Duration(minutes: 6)),
  );

  for (final (reason, url) in [
    ('credentials', 'http://user:pass@127.0.0.1:$_pushedHostPort'),
    ('a query', '$_pushedHostUrl?x=1'),
    ('a fragment', '$_pushedHostUrl#fragment'),
  ]) {
    test('A pushed URL with $reason is ignored and reported', () async {
      await launchPushingUrl(url);
      await appHost.waitForEvent(
        'n:log',
        where: (event) => eventAttributes(event)['ea'] == 'baseUrl',
      );
      await Future<void>.delayed(_settle);
      expect(await baseUrlLogMessages(), [_ignoredLog]);

      await relaunchOn(appHost);
      await pushedHost.expectNoRequest(_anyRequest, after: 0);
    });
  }

  test(
    'An unreachable pushed host falls back to the app URL and is tried again on the next launch',
    () async {
      await launchPushingUrl(_unreachableHostUrl);
      final after = await appHost.requestCount();

      // Foregrounds make the requests that fail on the closed port until the
      // SDK falls back.
      for (var cycle = 0; cycle < 8; cycle++) {
        if (await appHost.requestCount() > after) break;
        await device.sendToBackground();
        await Future<void>.delayed(const Duration(seconds: 1));
        await device.bringToForeground();
        await Future<void>.delayed(_settle);
      }
      await appHost.waitForEvent(
        'n:log',
        after: after,
        where: (event) =>
            eventAttributes(event)['ea'] == 'baseUrl' &&
            '${eventAttributes(event)['eb']}'.contains('unreachable'),
      );

      final reachableAgain = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        _unreachableHostPort,
      );
      final reachedPaths = <String>[];
      reachableAgain.listen((request) async {
        reachedPaths.add(request.uri.path);
        await request.drain<void>();
        request.response.write('{}');
        await request.response.close();
      });
      addTearDown(() => reachableAgain.close(force: true));

      await device.kill();
      await device.launch();
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (!reachedPaths.any((path) => path.contains(_sessionInit))) {
        if (DateTime.now().isAfter(deadline)) {
          fail('No session/init on the pushed host: $reachedPaths');
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    },
    skip: device.isIos
        ? null
        : '[platform difference] Android keeps an unreachable host suspended '
              'across launches (60 min), iOS only for the process',
  );

  test(
    'A changed app URL wins over the stored server URL, which returns with the original app URL',
    () async {
      await launchPushingUrl(_pushedHostUrl);
      await relaunchOn(pushedHost);
      // The app's backend under its new URL has no URL to push.
      await appHost.stubResponse(_sessionInit, {});
      await device.kill();

      await device.installOver(alternate: true);
      final pushedHostAfter = await pushedHost.requestCount();
      await relaunchOn(appHost);
      await Future<void>.delayed(_settle);
      await pushedHost.expectNoRequest(
        _anyRequest,
        after: pushedHostAfter,
        window: Duration.zero,
      );

      await device.kill();
      await device.installOver();
      final appHostAfter = await appHost.requestCount();
      await relaunchOn(pushedHost);
      await appHost.expectNoRequest(_anyRequest, after: appHostAfter);
    },
  );
}
