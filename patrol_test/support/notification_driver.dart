import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netmera_flutter_sdk/Netmera.dart';
import 'package:netmera_flutter_sdk/NotificationPermissionStatus.dart';
import 'package:patrol/patrol.dart';

import '../../integration_test/support/app_driver.dart';
import '../../integration_test/support/push_traffic.dart';
import '../../integration_test/support/stub_client.dart';

final pushSwitch = find.descendant(
  of: find.byKey(const ValueKey('notification.pushReceiving')),
  matching: find.byType(Switch),
);

Future<void> openNotificationPage(PatrolIntegrationTester $) async {
  await launchAppWithNativeAutomation($);
  await openMenu($.tester, ['home.menu.notification']);
}

/// Opens the Notification page and makes sure push permission is granted.
Future<void> openNotificationPageWithPushPermission(
  PatrolIntegrationTester $,
) async {
  await openNotificationPage($);
  if (await Netmera.checkNotificationPermission() !=
      NotificationPermissionStatus.granted) {
    await tapRegisterPushAndAllow($);
  }
}

Future<void> launchAppWithNativeAutomation(PatrolIntegrationTester $) async {
  // Native automation turns on iOS accessibility for the app; Flutter then
  // opens a semantics handle the test does not own and fails the test at its
  // end. The tests use no semantics finders, so the platform signal is ignored.
  final dispatcher = $.tester.binding.platformDispatcher;
  dispatcher.semanticsEnabledTestValue = false;
  addTearDown(dispatcher.clearSemanticsEnabledTestValue);

  await launchApp($.tester);
}

/// Taps Register Push and allows the system permission dialog.
Future<void> tapRegisterPushAndAllow(PatrolIntegrationTester $) async {
  await tapKey($.tester, 'notification.register');
  await dismissPageSizeWarning($);
  expect(
    await $.platform.mobile.isPermissionDialogVisible(
      timeout: const Duration(seconds: 5),
    ),
    isTrue,
    reason: 'The notification permission dialog did not open.',
  );
  await $.platform.mobile.grantPermissionWhenInUse();
  await pumpFor($.tester, const Duration(seconds: 1));
}

// Emulators with 16 KB pages warn about the app's non-aligned native
// libraries after every fresh install; the warning covers the permission
// dialog.
Future<void> dismissPageSizeWarning(PatrolIntegrationTester $) async {
  if (!Platform.isAndroid) return;
  try {
    await $.platform.android.tap(
      const AndroidSelector(text: 'OK'),
      timeout: const Duration(seconds: 3),
    );
  } on PatrolActionException {
    // The device shows no warning.
  }
}

/// Opens the Notification page with permission and push on, and returns once
/// the push traffic has settled.
Future<void> openNotificationPageWithPushOn(
  PatrolIntegrationTester $,
  StubClient stub,
) async {
  await openNotificationPageWithPushPermission($);
  // The grant may already have sent push/enable, so the switch is read only
  // after that traffic.
  await settlePushTraffic(stub);
  if (!await pushSwitchValue($)) {
    await togglePushReceiving($);
    await settlePushTraffic(stub);
  }
  expect(await pushSwitchValue($), isTrue);
  expect(await stub.count(pushEnable), greaterThan(0));
}

Future<void> togglePushReceiving(PatrolIntegrationTester $) =>
    tap($.tester, pushSwitch);

/// The switch after the page reads `isPushEnabled()` again.
Future<bool> pushSwitchValue(PatrolIntegrationTester $) async {
  await tapKey($.tester, 'notification.permission');
  await pumpFor($.tester, const Duration(seconds: 1));
  return $.tester.widget<Switch>(pushSwitch).value;
}

/// Without the permission `isPushEnabled()` is false, so the switch is off
/// and reaches `disablePush()` only after an `enablePush()`.
Future<void> optOutWithoutPermission(PatrolIntegrationTester $) async {
  expect(await pushSwitchValue($), isFalse);
  await togglePushReceiving($);
  await togglePushReceiving($);
}

/// Allows notifications through Register Push and comes back from the
/// background, as a user returning from the permission flow would.
Future<void> grantNotifications(PatrolIntegrationTester $) async {
  await tapRegisterPushAndAllow($);
  await foreground($);
}

/// Without a stay in the background Android may not see the app leave the
/// foreground (android-demo stays 1 s).
Future<void> foreground(
  PatrolIntegrationTester $, {
  Duration stay = const Duration(seconds: 1),
}) async {
  await $.platform.mobile.pressHome();
  await Future<void>.delayed(stay);
  await $.platform.mobile.openApp();
  await pumpFor($.tester, const Duration(seconds: 2));
}
