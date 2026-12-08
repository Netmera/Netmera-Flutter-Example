import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netmera_flutter_sdk/Netmera.dart';
import 'package:patrol/patrol.dart';

import '../../integration_test/support/app_driver.dart';
import '../../integration_test/support/stub_client.dart';

/// Action types of a Netmera push (`act.at`).
const openAppAction = 0;
const deeplinkAction = 1;
const webViewAction = 2;

/// Delivers a Netmera push and taps its notification from the background, as a
/// user would.
///
/// Android gets the FCM data through the plugin entry the demo's
/// FirebaseMessaging handler uses; the iOS simulator gets an APNs payload
/// through `simctl push`.
Future<void> openPush(
  PatrolIntegrationTester $,
  StubClient stub, {
  required String pushId,
  required String title,
  required Map<String, Object?> action,
}) async {
  final nm = {
    'pid': pushId,
    'pt': 1,
    'act': action,
    // The server always sends custom JSON.
    'prms': <String, Object?>{},
  };
  await $.platform.mobile.pressHome();
  if (Platform.isIOS) {
    await stub.pushToSimulator({
      'aps': {
        'alert': {'title': title, 'body': 'Body'},
      },
      '_nm': nm,
    });
    // Opening Notification Center while the banner is still on screen swipes
    // the banner instead; it moves there on its own after a few seconds.
    await Future<void>.delayed(const Duration(seconds: 8));
  } else {
    // The sender id of the FCM message; the native suite uses the same
    // placeholder.
    Netmera.onNetmeraFirebasePushMessageReceived('0000000000', {
      '_nm': jsonEncode({
        ...nm,
        'ps': {'ctitle': title, 'ctext': 'Body'},
      }),
    });
  }
  await $.platform.mobile.openNotifications();
  await $.platform.mobile.tapOnNotificationBySelector(
    Selector(textContains: title),
    timeout: const Duration(seconds: 10),
  );
  // The web view covers the app, which draws no frames to pump until
  // [closeWebView] closes it.
  if (Platform.isAndroid && action['at'] == webViewAction) return;
  await pumpFor($.tester, const Duration(seconds: 2));
}

/// Closes the web view a push opened on Android, so the app draws frames
/// again and the test can finish. Back does nothing while the page is still
/// loading (seen on the emulator), so it is pressed until the app is in front
/// again. (Querying the web view itself through UiAutomator hangs while it
/// loads.)
Future<void> closeWebView(PatrolIntegrationTester $) async {
  if (!Platform.isAndroid) return;
  bool resumed() =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  for (var press = 0; press < 10; press++) {
    await $.platform.android.pressBack();
    // Checked often, so no extra Back reaches the app once it is in front.
    for (var check = 0; check < 10 && !resumed(); check++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (resumed()) {
      await pumpFor($.tester, const Duration(seconds: 2));
      return;
    }
  }
  fail('The web view did not close');
}
