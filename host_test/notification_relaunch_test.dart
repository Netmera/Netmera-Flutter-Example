@Timeout(Duration(minutes: 3))
library;

import 'package:flutter_test/flutter_test.dart';

import '../integration_test/support/push_traffic.dart';
import '../integration_test/support/stub_client.dart';
import 'support/app_device.dart';

/// Covers the launch traffic and the late push requests the native suites
/// wait for.
const _window = Duration(seconds: 8);

void main() {
  final device = AppDevice.fromEnvironment();
  final stub = StubClient();

  setUp(() async {
    await device.kill();
    await stub.reset();
    await device.installClean();
    await device.grantPushPermission();
  });
  tearDownAll(() async {
    await device.kill();
    stub.close();
  });

  Future<void> launchWithPushEnabled() async {
    await device.launch();
    await stub.waitForRequest(pushEnable);
    await Future<void>.delayed(_window);
    await device.kill();
  }

  test(
    'A relaunch and a background stay without changes send no push request',
    () async {
      await launchWithPushEnabled();

      final after = await stub.requestCount();
      await device.launch();
      await stub.waitForRequest('session/init', after: after);
      await Future<void>.delayed(_window);
      await device.sendToBackground();
      await Future<void>.delayed(const Duration(seconds: 3));
      await device.bringToForeground();
      await Future<void>.delayed(_window);

      expect(await stub.count(pushEnable, after: after), 0);
      expect(await stub.count(pushDisable, after: after), 0);
    },
  );

  test(
    'A new base URL sends push/enable exactly once',
    () async {
      await launchWithPushEnabled();

      await device.installOver(alternate: true);
      final after = await stub.requestCount();
      await device.launch();

      await expectSinglePushRequest(stub, pushEnable, after: after);
    },
    skip: device.isIos
        ? null
        : '[platform difference] Android sends the push state again on an '
              'API key change, not on a base URL change',
  );
}
