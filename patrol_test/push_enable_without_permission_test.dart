import 'package:flutter_test/flutter_test.dart';
import 'package:netmera_flutter_sdk/Netmera.dart';
import 'package:netmera_flutter_sdk/NotificationPermissionStatus.dart';
import 'package:patrol/patrol.dart';

import '../integration_test/support/push_traffic.dart';
import '../integration_test/support/stub_client.dart';
import 'support/notification_driver.dart';

void main() {
  final stub = StubClient();
  tearDownAll(stub.close);
  setUp(stub.reset);

  patrolTest(
    'enablePush without permission sends push enable once notifications are granted',
    ($) async {
      await openNotificationPage($);
      // Each file runs on a fresh install.
      expect(
        await Netmera.checkNotificationPermission(),
        NotificationPermissionStatus.notDetermined,
      );
      await optOutWithoutPermission($);
      await Future<void>.delayed(quietWindow);
      final after = await stub.requestCount();

      await togglePushReceiving($);
      await stub.expectNoRequest(pushEnable, after: after, window: quietWindow);
      await grantNotifications($);

      await expectSinglePushRequest(stub, pushEnable, after: after);
    },
  );
}
