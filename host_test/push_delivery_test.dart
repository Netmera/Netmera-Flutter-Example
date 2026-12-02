@Timeout(Duration(minutes: 3))
library;

import 'package:flutter_test/flutter_test.dart';

import '../integration_test/support/stub_client.dart';
import 'support/app_device.dart';

const _pushId = 'e2e-campaign-push';
const _arrivalTimeout = Duration(seconds: 20);
const _negativeWindow = Duration(seconds: 10);
// iOS: simctl returns before the app leaves the foreground, and a push that
// arrives before then is shown and reported as a foreground push.
const _backgroundSettle = Duration(seconds: 3);

enum _AppState { foreground, background, notRunning }

/// Push delivery event (`n:prd`) for a standard campaign push. The SDK sends
/// it only when the push asks for it (`dr`).
///
/// iOS: `simctl push` neither starts the Notification Service Extension nor
/// wakes the app, so only the cases that need neither run here; the others
/// need a device.
void main() {
  final device = AppDevice.fromEnvironment();
  final stub = StubClient();
  var pushCount = 0;

  setUpAll(() async {
    await device.kill();
    await device.installClean();
    await device.grantPushPermission();
  });

  Future<void> relaunch() async {
    await device.kill();
    final after = await stub.requestCount();
    await device.launch();
    await stub.waitForRequest('session/init', after: after);
  }

  setUp(() async {
    await stub.reset();
    await relaunch();
  });
  tearDownAll(() async {
    await device.kill();
    stub.close();
  });

  /// Unique per push, so a test counts only the deliveries of its own push.
  String newPushInstanceId() =>
      'e2e-${DateTime.now().millisecondsSinceEpoch}-${pushCount++}';

  Future<List<Map<String, dynamic>>> deliveries(String pushInstanceId) async =>
      (await stub.events())
          .where(
            (event) =>
                event['code'] == 'n:prd' && event['piid'] == pushInstanceId,
          )
          .toList();

  /// Returns the push instance id. [deliveryRequested] null leaves `dr` out.
  Future<String> deliverIn(
    _AppState state, {
    required bool? deliveryRequested,
    bool mutableContent = false,
  }) async {
    switch (state) {
      case _AppState.foreground:
        break;
      case _AppState.background:
        await device.sendToBackground();
        await Future<void>.delayed(_backgroundSettle);
      case _AppState.notRunning:
        await device.endInBackground();
    }
    final pushInstanceId = newPushInstanceId();
    final title = 'Campaign $pushInstanceId';
    await device.receivePush(
      {
        'pid': _pushId,
        'piid': pushInstanceId,
        'pt': 1,
        'act': {'at': 0},
        'dr': ?deliveryRequested,
      },
      title: title,
      mutableContent: mutableContent,
    );
    if (!device.isIos) {
      final deadline = DateTime.now().add(_arrivalTimeout);
      while (!await device.showsNotification(title)) {
        if (DateTime.now().isAfter(deadline)) {
          fail('The SDK did not show the push');
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    return pushInstanceId;
  }

  Future<void> expectPushDeliverySentOnce(String pushInstanceId) async {
    final deadline = DateTime.now().add(_arrivalTimeout);
    while ((await deliveries(pushInstanceId)).isEmpty) {
      if (DateTime.now().isAfter(deadline)) {
        fail('n:prd was not sent. Received: ${await stub.requests()}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    expect((await deliveries(pushInstanceId)).first['fs'], _pushId);
    await Future<void>.delayed(_negativeWindow);
    expect(await deliveries(pushInstanceId), hasLength(1));
  }

  /// A missing n:prd could also mean the event never left the app. A control
  /// push that asks for delivery, sent to the relaunched app in the
  /// foreground, shows that events reach the stub, and the push under test
  /// must still be unreported after it.
  Future<void> expectNoPushDelivery(String pushInstanceId) async {
    await Future<void>.delayed(_negativeWindow);
    expect(await deliveries(pushInstanceId), isEmpty);

    await relaunch();
    await expectPushDeliverySentOnce(
      await deliverIn(
        _AppState.foreground,
        deliveryRequested: true,
        mutableContent: true,
      ),
    );
    expect(await deliveries(pushInstanceId), isEmpty);
  }

  test('a push received in the foreground sends n:prd once', () async {
    await expectPushDeliverySentOnce(
      await deliverIn(
        _AppState.foreground,
        deliveryRequested: true,
        mutableContent: true,
      ),
    );
  });

  group('iOS', skip: !device.isIos, () {
    test(
      'a push without mutable-content received in the foreground sends n:prd once',
      () async {
        await expectPushDeliverySentOnce(
          await deliverIn(_AppState.foreground, deliveryRequested: true),
        );
      },
    );

    // Neither the extension nor the app runs for this push, so nothing can
    // report it.
    test(
      'a push without mutable-content or content-available received in the background sends no n:prd',
      () async {
        await expectNoPushDelivery(
          await deliverIn(_AppState.background, deliveryRequested: true),
        );
      },
    );

    test(
      'a push without mutable-content or content-available received by a terminated app sends no n:prd',
      () async {
        await expectNoPushDelivery(
          await deliverIn(_AppState.notRunning, deliveryRequested: true),
        );
      },
    );
  });

  group('Android', skip: device.isIos, () {
    test('a push received in the background sends n:prd once', () async {
      await expectPushDeliverySentOnce(
        await deliverIn(_AppState.background, deliveryRequested: true),
      );
    });

    test(
      'a push received while the app is not running sends n:prd once',
      () async {
        await expectPushDeliverySentOnce(
          await deliverIn(_AppState.notRunning, deliveryRequested: true),
        );
      },
    );

    for (final state in _AppState.values) {
      test(
        'a push that does not ask for delivery sends no n:prd (${state.name})',
        () async {
          await expectNoPushDelivery(
            await deliverIn(state, deliveryRequested: false),
          );
        },
      );
    }

    test(
      'a push without the delivery flag sends no n:prd in the foreground',
      () async {
        await expectNoPushDelivery(
          await deliverIn(_AppState.foreground, deliveryRequested: null),
        );
      },
    );
  });
}
