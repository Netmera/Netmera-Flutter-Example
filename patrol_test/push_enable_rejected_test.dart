import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netmera_flutter_sdk/Netmera.dart';
import 'package:patrol/patrol.dart';

import '../integration_test/support/push_traffic.dart';
import '../integration_test/support/stub_client.dart';
import 'support/notification_driver.dart';

void main() {
  final stub = StubClient();
  tearDownAll(stub.close);
  setUp(stub.reset);

  // Apps often call enablePush() on every start; after a rejection the SDK
  // must not send the unchanged state again in the same launch.
  patrolTest(
    'After a push enable rejected with 403, repeated enablePush calls send nothing',
    ($) async {
      await openNotificationPage($);
      final after = await stub.requestCount();
      await stub.stubStatus(pushEnable, status: HttpStatus.forbidden);
      await tapRegisterPushAndAllow($);
      await stub.waitForRequest(pushEnable, after: after);
      await settlePushTraffic(stub);
      final rejected = await stub.count(pushEnable, after: after);

      for (var call = 0; call < 3; call++) {
        Netmera.enablePush();
      }
      await Future<void>.delayed(quietWindow);

      expect(await stub.count(pushEnable, after: after), rejected);
      expect(await stub.count(pushDisable, after: after), 0);
    },
  );
}
