import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netmera_flutter_sdk/Netmera.dart';
import 'package:patrol/patrol.dart';

import '../integration_test/support/push_traffic.dart';
import '../integration_test/support/stub_client.dart';
import 'support/notification_driver.dart';

/// Push type of a config update push.
const _configPush = 8;

void main() {
  final stub = StubClient();
  tearDownAll(stub.close);
  setUp(stub.reset);

  Future<void> waitForCount(
    String path,
    int count, {
    required int after,
  }) async {
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (await stub.count(path, after: after) < count) {
      if (DateTime.now().isAfter(deadline)) {
        fail('Fewer than $count requests to "$path"');
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }

  patrolTest(
    'disablePush sends one push disable and isPushEnabled turns false',
    ($) async {
      await openNotificationPageWithPushOn($, stub);
      final after = await stub.requestCount();

      await togglePushReceiving($);

      expect(await Netmera.isPushEnabled(), isFalse);
      await expectSinglePushRequest(stub, pushDisable, after: after);
    },
  );

  patrolTest(
    'After quick opt-in and opt-out calls the last push request matches the last call',
    ($) async {
      await openNotificationPageWithPushOn($, stub);
      final after = await stub.requestCount();

      for (var call = 0; call < 5; call++) {
        await $.tester.tap(pushSwitch);
        await $.tester.pump(const Duration(milliseconds: 50));
      }
      // Precondition: all five taps landed, so the last call was disablePush().
      expect($.tester.widget<Switch>(pushSwitch).value, isFalse);
      await Future<void>.delayed(quietWindow * 2);

      final pushPaths = [
        for (final request in (await stub.requests()).skip(after))
          if (request.path.contains(pushEnable) ||
              request.path.contains(pushDisable))
            request.path,
      ];
      expect(pushPaths, isNotEmpty);
      expect(pushPaths.last, contains(pushDisable));
      expect(await pushSwitchValue($), isFalse);
    },
  );

  for (final status in [
    HttpStatus.requestTimeout,
    HttpStatus.tooManyRequests,
  ]) {
    patrolTest(
      'A push disable failed with $status is sent again on foreground',
      ($) async {
        await openNotificationPageWithPushOn($, stub);
        final after = await stub.requestCount();
        await stub.stubStatus(pushDisable, status: status);
        await togglePushReceiving($);
        await stub.waitForRequest(pushDisable, after: after);
        await settlePushTraffic(stub);
        final sent = await stub.count(pushDisable, after: after);

        await foreground($);

        await waitForCount(pushDisable, sent + 1, after: after);
      },
    );
  }

  patrolTest('A foreground while push disable is pending sends no duplicate', (
    $,
  ) async {
    await openNotificationPageWithPushOn($, stub);
    final after = await stub.requestCount();
    await stub.stubStatus(pushDisable, delay: const Duration(seconds: 25));
    await togglePushReceiving($);

    // The Android SDK sends requests one at a time, so the app open events
    // queue behind the pending push/disable; they are awaited after the cycles.
    final cyclesStart = await stub.requestCount();
    for (var cycle = 0; cycle < 3; cycle++) {
      final pending = await stub.waitForRequest(pushDisable, after: after);
      expect(pending.answered, isFalse, reason: 'Precondition: cycle $cycle');
      await foreground($);
    }
    await stub.waitForEvent(
      appOpen,
      after: cyclesStart,
      timeout: const Duration(seconds: 40),
    );
    await stub.waitForRequest(
      pushDisable,
      after: after,
      where: (request) => request.answered,
      timeout: const Duration(seconds: 40),
    );
    await Future<void>.delayed(quietWindow);

    expect(await stub.count(pushDisable, after: after), 1);
  });

  patrolTest(
    'After a push enable rejected with 403, push disable is skipped and push enable is sent again',
    ($) async {
      await openNotificationPage($);
      final after = await stub.requestCount();
      await stub.stubStatus(pushEnable, status: HttpStatus.forbidden);
      await tapRegisterPushAndAllow($);
      await stub.waitForRequest(pushEnable, after: after);
      await settlePushTraffic(stub);
      expect(await pushSwitchValue($), isTrue, reason: 'Precondition');

      await togglePushReceiving($);
      await stub.expectNoRequest(
        pushDisable,
        after: after,
        window: quietWindow,
      );
      await togglePushReceiving($);

      await waitForCount(pushEnable, 2, after: after);
      await Future<void>.delayed(quietWindow);
      expect(await stub.count(pushEnable, after: after), 2);
    },
    // iOS treats the backend value as unknown after a failed request and
    // sends push/disable.
    skip: Platform.isIOS,
  );

  patrolTest(
    'A config push that brings opt sends the push state once',
    ($) async {
      await openNotificationPageWithPushOn($, stub);
      await stub.stubResponse('config/get', {
        'cfg': {'v': 5, 'opt': true},
      });
      final after = await stub.requestCount();

      // The sender id of the FCM message; the native suite uses the same
      // placeholder.
      Netmera.onNetmeraFirebasePushMessageReceived('0000000000', {
        '_nm': jsonEncode({
          'pid': 'e2e-config-push-opt',
          'pt': _configPush,
          'cfgV': 5,
        }),
      });

      await stub.waitForRequest('config/get', after: after);
      await expectSinglePushRequest(
        stub,
        pushEnable,
        after: after,
        source: sourceApp,
      );
    },
    // onNetmeraFirebasePushMessageReceived is Android-only (FCM).
    skip: Platform.isIOS,
  );
}
