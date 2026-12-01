import 'package:flutter_test/flutter_test.dart';

import 'stub_client.dart';

const pushEnable = 'push/enable';
const pushDisable = 'push/disable';

/// The app-open event, fired when the app comes to the foreground.
const appOpen = 'n:oa';

/// Sources of a push request (`src`): the system permission or the app's
/// enablePush/disablePush.
const sourceSystem = 0;
const sourceApp = 1;

/// Longer than the native suites' negative window: late push requests follow
/// the launch traffic.
const quietWindow = Duration(seconds: 5);

Future<int> _pushRequestCount(StubClient stub) async =>
    await stub.count(pushEnable) + await stub.count(pushDisable);

/// Returns after a quiet window with no new push request, so the last
/// response has been handled.
Future<void> settlePushTraffic(StubClient stub) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    final sent = await _pushRequestCount(stub);
    await Future<void>.delayed(quietWindow);
    if (await _pushRequestCount(stub) == sent) return;
  }
  fail('Push requests kept coming: ${await stub.requests()}');
}

/// Exactly one request to [path] and none to the opposite one after [after];
/// [source] is checked when given.
Future<void> expectSinglePushRequest(
  StubClient stub,
  String path, {
  required int after,
  int? source,
}) async {
  final request = await stub.waitForRequest(path, after: after);
  await Future<void>.delayed(quietWindow);
  final opposite = path == pushEnable ? pushDisable : pushEnable;
  expect(
    {
      path: await stub.count(path, after: after),
      opposite: await stub.count(opposite, after: after),
    },
    {path: 1, opposite: 0},
  );
  if (source != null) {
    expect((request.jsonBody as Map<String, dynamic>)['src'], source);
  }
}

Future<void> expectNoPushRequest(StubClient stub, {required int after}) async {
  await stub.expectNoRequest(pushEnable, after: after, window: quietWindow);
  await stub.expectNoRequest(pushDisable, after: after, window: Duration.zero);
}
