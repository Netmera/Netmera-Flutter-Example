@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../integration_test/support/push_traffic.dart';
import '../integration_test/support/stub_client.dart';
import 'support/app_device.dart';

const _sessionInit = 'session/init';

/// Without a stay in the background Android may not see the app leave the
/// foreground (android-demo stays 1 s).
const _backgroundStay = Duration(seconds: 1);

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

  /// Fresh install with config v1; returns once its push state is synced.
  Future<void> launchWithSyncedPushState() async {
    await stub.stubResponse(_sessionInit, {
      'cfg': {'v': 1},
    });
    await device.launch();
    await stub.waitForRequest(pushEnable);
    await settlePushTraffic(stub);
  }

  /// Without [cfg] the response says the device's config version is current,
  /// as the backend does.
  Future<int> relaunchWithConfig([Map<String, Object?>? cfg]) async {
    await device.kill();
    await stub.stubResponse(_sessionInit, {'cfg': ?cfg});
    final after = await stub.requestCount();
    await device.launch();
    await stub.waitForRequest(_sessionInit, after: after);
    return after;
  }

  group('Config opt', () {
    test(
      'opt with a new config version sends the unchanged push state once',
      () async {
        await launchWithSyncedPushState();

        final after = await relaunchWithConfig({'v': 2, 'opt': true});

        // android-demo checks the source here; swift-demo does not, and iOS
        // sends 0.
        await expectSinglePushRequest(
          stub,
          pushEnable,
          after: after,
          source: device.isIos ? null : sourceApp,
        );
      },
    );

    test(
      'notifications turned off while closed send one push/disable, and opt sends it again',
      () async {
        await launchWithSyncedPushState();
        await device.kill();
        await device.revokePushPermission();
        final afterRevoke = await relaunchWithConfig();
        await expectSinglePushRequest(stub, pushDisable, after: afterRevoke);
        await settlePushTraffic(stub);

        final after = await relaunchWithConfig({'v': 2, 'opt': true});

        await expectSinglePushRequest(
          stub,
          pushDisable,
          after: after,
          source: sourceSystem,
        );
      },
    );

    test(
      'after a successful opt sync, later launches with the same version send no push state',
      () async {
        await launchWithSyncedPushState();
        await expectSinglePushRequest(
          stub,
          pushEnable,
          after: await relaunchWithConfig({'v': 2, 'opt': true}),
        );

        for (var launch = 0; launch < 2; launch++) {
          final after = await relaunchWithConfig();
          final sessionInit = await stub.waitForRequest(
            _sessionInit,
            after: after,
          );
          expect((sessionInit.jsonBody as Map<String, dynamic>)['cfgV'], 2);
          await expectNoPushRequest(stub, after: after);
        }
      },
    );

    test(
      'opt with a newer config version sends the push state again',
      () async {
        await launchWithSyncedPushState();
        await expectSinglePushRequest(
          stub,
          pushEnable,
          after: await relaunchWithConfig({'v': 2, 'opt': true}),
        );

        final after = await relaunchWithConfig({'v': 3, 'opt': true});

        await expectSinglePushRequest(stub, pushEnable, after: after);
      },
    );

    test(
      'a failed opt sync is retried on the next launch until it succeeds',
      () async {
        await launchWithSyncedPushState();
        await stub.stubStatus(
          pushEnable,
          status: HttpStatus.internalServerError,
        );
        final failedLaunch = await relaunchWithConfig({'v': 2, 'opt': true});
        await stub.waitForRequest(pushEnable, after: failedLaunch);
        await settlePushTraffic(stub);

        await stub.stubStatus(pushEnable);
        await expectSinglePushRequest(
          stub,
          pushEnable,
          after: await relaunchWithConfig(),
        );

        await expectNoPushRequest(stub, after: await relaunchWithConfig());
      },
    );
  });

  /// Background and foreground without a relaunch.
  Future<void> backgroundAndForeground() async {
    await device.sendToBackground();
    await Future<void>.delayed(_backgroundStay);
    await device.bringToForeground();
  }

  /// [backgroundAndForeground]; returns once the app open reached the stub.
  Future<void> foregroundAgain() async {
    final after = await stub.requestCount();
    await backgroundAndForeground();
    await stub.waitForEvent(appOpen, after: after);
  }

  /// Fresh install whose launch-time push/enable gets [status]; returns once
  /// the push traffic has settled.
  Future<void> launchWithPushEnableFailing(int status) async {
    await stub.stubStatus(pushEnable, status: status);
    await device.launch();
    await stub.waitForRequest(pushEnable);
    await settlePushTraffic(stub);
  }

  test(
    'a push/enable rejected with 403 is not resent in the same launch after the backend recovers',
    () async {
      await launchWithPushEnableFailing(HttpStatus.forbidden);
      await stub.stubStatus(pushEnable);
      final after = await stub.requestCount();

      await foregroundAgain();

      await stub.expectNoRequest(pushEnable, after: after, window: quietWindow);
    },
  );

  test(
    'a push/enable rejected with 400 is not resent in the same launch but once after a relaunch',
    () async {
      await launchWithPushEnableFailing(HttpStatus.badRequest);
      final rejected = await stub.requestCount();

      await foregroundAgain();
      await foregroundAgain();
      await stub.expectNoRequest(
        pushEnable,
        after: rejected,
        window: quietWindow,
      );

      await stub.stubStatus(pushEnable);
      await expectSinglePushRequest(
        stub,
        pushEnable,
        after: await relaunchWithConfig(),
      );
    },
  );

  test(
    'a push/enable failed with 500 is sent again on the next launch and then no more',
    () async {
      await launchWithPushEnableFailing(HttpStatus.internalServerError);

      await stub.stubStatus(pushEnable);
      await expectSinglePushRequest(
        stub,
        pushEnable,
        after: await relaunchWithConfig(),
      );

      await expectNoPushRequest(stub, after: await relaunchWithConfig());
    },
  );
}
