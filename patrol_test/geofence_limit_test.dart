import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:patrol/patrol.dart';

import '../integration_test/support/app_driver.dart';
import '../integration_test/support/stub_client.dart';
import 'support/notification_driver.dart';

/// geofence_limit_test.stub.json configures 12 geofences at launch.
const _configured = 12;

const _monitoringDiagnostic = 'n:log';

void main() {
  // Resetting would drop the launch-time response from the seed file.
  final stub = StubClient();
  tearDownAll(stub.close);

  bool geofenceDiagnostic(Map<String, dynamic> event, String text) {
    final attributes = eventAttributes(event);
    return attributes['ea'] == 'geofence' &&
        '${attributes['eb']}'.contains(text);
  }

  /// The attributes of the first geofence diagnostic containing [text]; on a
  /// timeout the failure lists every diagnostic received, so a changed log
  /// text shows up in the message.
  Future<Map<String, dynamic>> waitForGeofenceLog(
    String text, {
    int after = 0,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    try {
      return eventAttributes(
        await stub.waitForEvent(
          _monitoringDiagnostic,
          after: after,
          where: (event) => geofenceDiagnostic(event, text),
          timeout: timeout,
        ),
      );
    } on TimeoutException catch (timeout) {
      final received = [
        for (final event in await stub.events(after: after))
          if (event['code'] == _monitoringDiagnostic) eventAttributes(event),
      ].map((attributes) => '${attributes['ea']}: ${attributes['eb']}');
      fail(
        'No geofence diagnostic containing "$text". '
        'Diagnostics: ${received.toList()}. ${timeout.message}',
      );
    }
  }

  patrolTest(
    'Lowering the active region limit below the configured geofences reports the controller region',
    ($) async {
      await launchAppWithNativeAutomation($);
      // Monitoring needs the Always permission and a known location; ~2 km
      // from the geofences.
      await stub.setSimulatorLocation(41.0262, 28.9784, always: true);
      final started = await waitForGeofenceLog(
        'Geofence monitoring started.',
        timeout: const Duration(seconds: 30),
      );
      expect(started['eb'], contains('configured=$_configured'));
      expect(started['eb'], contains('controllerRegion=false'));
      await openMenu($.tester, ['home.menu.location']);

      final after = await stub.requestCount();
      await tapKey($.tester, 'location.setMaxActiveRegion');

      final limited = await waitForGeofenceLog(
        'controllerRegion=true',
        after: after,
      );
      expect(limited['eb'], contains('limit=10'));
    },
    // The Android SDK only logs geofence monitoring locally.
    skip: !Platform.isIOS,
  );
}
