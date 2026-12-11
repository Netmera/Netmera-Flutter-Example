import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netmera_flutter_sdk/Netmera.dart';
import 'package:patrol/patrol.dart';

import '../integration_test/support/app_driver.dart';
import '../integration_test/support/stub_client.dart';
import 'support/notification_driver.dart';
import 'support/push_driver.dart';

/// Push style of a slider push (`ps.id`).
const _sliderStyle = 2;

const _deeplink = 'netmeraflutterexample://e2e-slider-deeplink?key=value';

/// The slider shows one item at a time in the notification's expanded view;
/// the SDK sets a tap action on its image and on the next arrow.
const _sliderImage = AndroidSelector(
  resourceName: 'com.netmera.demo.flutter:id/ivImage',
);
const _sliderNext = AndroidSelector(
  resourceName: 'com.netmera.demo.flutter:id/ivNext',
);

/// iOS shows the slider in the notification content extension, which opens
/// only with a long press on the notification; Patrol 4.10 cannot long press
/// outside the app.
final _skip = Platform.isIOS;

void main() {
  final stub = StubClient();
  tearDownAll(stub.close);
  setUp(stub.reset);

  /// Delivers a slider push with a deeplink, a web view and an open app item
  /// while the app is in the background, and opens the notification shade.
  Future<void> receiveSliderPush(
    PatrolIntegrationTester $, {
    required String pushId,
    required String title,
  }) async {
    await openNotificationPageWithPushPermission($);
    await $.platform.mobile.pressHome();
    // A new path on every run, so an image cached by an earlier run cannot
    // hide the download.
    final imagePath = '/$pushId-${DateTime.now().millisecondsSinceEpoch}.png';
    final item = {'bpp': 'http://127.0.0.1:${stub.port}$imagePath'};
    final after = await stub.requestCount();
    // The sender id of the FCM message; the native suite uses the same
    // placeholder.
    Netmera.onNetmeraFirebasePushMessageReceived('0000000000', {
      '_nm': jsonEncode({
        'pid': pushId,
        'pt': 1,
        'act': {'at': openAppAction},
        'prms': <String, Object?>{},
        'ps': {
          'ctitle': title,
          'ctext': 'Body',
          'id': _sliderStyle,
          'crsl': [
            {
              'id': '0',
              'act': {'at': deeplinkAction, 'uri': _deeplink},
              ...item,
            },
            {
              'id': '1',
              'act': {
                'at': webViewAction,
                'url': 'http://127.0.0.1:${stub.port}/e2e-slider-web-view',
              },
              ...item,
            },
            {
              'id': '2',
              'act': {'at': openAppAction},
              ...item,
            },
          ],
        },
      }),
    });
    await stub.waitForRequest(imagePath, after: after);
    await $.platform.mobile.openNotifications();
  }

  /// Moves the slider forward [steps] items and taps the item shown. It does
  /// not pump: a web view item leaves no frames to pump, so callers that
  /// return to the app pump themselves.
  Future<void> tapItem(PatrolIntegrationTester $, int steps) async {
    const timeout = Duration(seconds: 10);
    for (var step = 0; step < steps; step++) {
      await $.platform.android.tap(_sliderNext, timeout: timeout);
      // The SDK posts the notification again with the next item.
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    await $.platform.android.tap(_sliderImage, timeout: timeout);
  }

  Future<void> expectPushOpen(StubClient stub, String pushId, int after) async {
    final pushOpen = await stub.waitForEvent('n:po', after: after);
    expect(eventAttributes(pushOpen)['fs'], pushId);
  }

  patrolTest('Tapping the first slider item opens its deeplink', ($) async {
    await receiveSliderPush($, pushId: 'e2e-slider-1', title: 'E2E slider 1');
    await tapItem($, 0);

    await pumpUntilFound($.tester, find.text('Deeplink url is: $_deeplink'));
  }, skip: _skip);

  patrolTest('Tapping the second slider item loads its web view URL', (
    $,
  ) async {
    await receiveSliderPush($, pushId: 'e2e-slider-2', title: 'E2E slider 2');
    final after = await stub.requestCount();
    await tapItem($, 1);

    await stub.waitForRequest('/e2e-slider-web-view', after: after);
    await closeWebView($);
  }, skip: _skip);

  patrolTest('Tapping the third slider item opens the app', ($) async {
    await receiveSliderPush($, pushId: 'e2e-slider-3', title: 'E2E slider 3');
    final after = await stub.requestCount();
    await tapItem($, 2);
    await pumpFor($.tester, const Duration(seconds: 2));

    await expectPushOpen(stub, 'e2e-slider-3', after);
  }, skip: _skip);

  patrolTest(
    'Tapping the slider notification outside its items opens the app',
    ($) async {
      await receiveSliderPush($, pushId: 'e2e-slider-4', title: 'E2E slider 4');
      final after = await stub.requestCount();
      await $.platform.mobile.tapOnNotificationBySelector(
        Selector(textContains: 'E2E slider 4'),
        timeout: const Duration(seconds: 10),
      );
      await pumpFor($.tester, const Duration(seconds: 2));

      await expectPushOpen(stub, 'e2e-slider-4', after);
    },
    skip: _skip,
  );
}
