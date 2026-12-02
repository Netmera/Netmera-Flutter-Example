import 'package:flutter_test/flutter_test.dart';
import 'package:netmera_flutter_sdk/Netmera.dart';
import 'package:netmera_flutter_sdk/NotificationPermissionStatus.dart';
import 'package:patrol/patrol.dart';

import '../integration_test/support/push_traffic.dart';
import '../integration_test/support/stub_client.dart';
import 'support/notification_driver.dart';

const _sessionInit = 'session/init';

void main() {
  // Resetting would drop the launch-time response from the seed file, which
  // holds back the launch's session/init response.
  final stub = StubClient();
  tearDownAll(stub.close);

  patrolTest(
    'An opt-out made before session init completes stays when notifications are granted',
    ($) async {
      await openNotificationPage($);
      // Each file runs on a fresh install.
      expect(
        await Netmera.checkNotificationPermission(),
        NotificationPermissionStatus.notDetermined,
      );
      await optOutWithoutPermission($);
      await stub.waitForRequest(_sessionInit);
      // Patrol can launch the app once to list the tests before running them,
      // so this launch's session/init is the last one.
      final received = await stub.requests();
      final launchIndex = received.lastIndexWhere(
        (request) => request.path.contains(_sessionInit),
      );
      expect(received[launchIndex].answered, isFalse, reason: 'Precondition');

      await stub.waitForRequest(
        _sessionInit,
        after: launchIndex,
        where: (request) => request.answered,
        timeout: const Duration(seconds: 30),
      );
      await Future<void>.delayed(quietWindow);
      await stub.clearResponses();
      final after = await stub.requestCount();

      await grantNotifications($);
      await stub.waitForEvent(appOpen, after: after);

      await stub.expectNoRequest(pushEnable, after: after, window: quietWindow);
      expect(await pushSwitchValue($), isFalse);
    },
  );
}
