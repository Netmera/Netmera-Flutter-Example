import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:netmera_flutter_sdk/Netmera.dart';

import 'support/app_driver.dart';
import 'support/remote_config_push.dart';
import 'support/stub_client.dart';

const _path = 'remote-config/variables';

// Kill stops the SDK for the rest of the app process, so it has its own file
// (each file runs in a fresh app launch).
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final stub = StubClient();
  tearDownAll(stub.close);

  testWidgets(
    'After Kill Netmera a fetch fails without a request, the cache is unavailable and a push fetches nothing',
    (tester) async {
      await launchApp(tester);
      // The SDK starts with the app, before the test can reset the stub.
      await stub.waitForRequest('session/init');
      await stub.reset();
      await stub.stubResponse(_path, {
        'version': 1,
        'config': {'title': 'Hello'},
      });
      await Netmera.fetchRemoteConfig();
      await openMenu(tester, ['home.menu.core', 'core.menu.kill']);
      await backToHome(tester);
      await openMenu(tester, ['home.menu.remoteConfig']);
      final after = await stub.requestCount();

      await tapKey(tester, 'remoteConfig.fetch');
      await pumpUntilFound(
        tester,
        find.textContaining('Fetch failed (notOperating)'),
      );
      await tapKey(tester, 'remoteConfig.getConfig');

      await pumpUntilFound(
        tester,
        find.text('getRemoteConfig() returned null'),
      );
      expect(find.text('No cached config'), findsOneWidget);
      await stub.expectNoRequest(_path, after: after);

      if (Platform.isAndroid) {
        // A killed SDK ignores pushes, so there is no arrival to wait for: a
        // longer window instead.
        deliverRemoteConfigPush(2);
        await stub.expectNoRequest(
          _path,
          after: after,
          window: const Duration(seconds: 10),
        );
      }
    },
  );
}
