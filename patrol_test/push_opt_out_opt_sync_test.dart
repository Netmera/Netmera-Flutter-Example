import 'package:flutter_test/flutter_test.dart';
import 'package:patrol/patrol.dart';

import '../integration_test/support/push_traffic.dart';
import '../integration_test/support/stub_client.dart';
import 'support/notification_driver.dart';

/// push_opt_out_opt_sync_test.stub.json starts the app with config v1 and a
/// 1 s session expiry, so a short stay in the background starts a new session
/// whose session/init brings the next config without a relaunch.
const _sessionInit = 'session/init';

void main() {
  // Resetting would drop the launch-time response from the seed file.
  final stub = StubClient();
  tearDownAll(stub.close);

  patrolTest(
    'For a user opted out in the app, opt sends push disable once with the app as source',
    ($) async {
      await openNotificationPageWithPushOn($, stub);
      final optOut = await stub.requestCount();
      await togglePushReceiving($);
      await stub.waitForRequest(pushDisable, after: optOut);
      await settlePushTraffic(stub);

      await stub.stubResponse(_sessionInit, {
        'cfg': {'v': 2, 'opt': true, 'sei': 1},
      });
      final after = await stub.requestCount();
      await foreground($, stay: const Duration(seconds: 3));
      await stub.waitForRequest(_sessionInit, after: after);

      await expectSinglePushRequest(
        stub,
        pushDisable,
        after: after,
        source: sourceApp,
      );
    },
  );
}
