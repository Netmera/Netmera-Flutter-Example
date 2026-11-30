@Timeout(Duration(minutes: 3))
library;

import 'package:flutter_test/flutter_test.dart';

import '../integration_test/support/stub_client.dart';
import 'support/app_device.dart';

const _path = 'remote-config/variables';

/// Covers the launch traffic; the SDK fetches right after session/init.
const _window = Duration(seconds: 8);

void main() {
  final device = AppDevice.fromEnvironment();
  final stub = StubClient();

  setUp(() async {
    await device.kill();
    await stub.reset();
    await device.installClean();
  });
  tearDownAll(() async {
    await device.kill();
    stub.close();
  });

  Future<void> stubLaunch({required int announced, required int served}) async {
    await stub.stubResponse('session/init', {'rcmv': announced});
    await stub.stubResponse(_path, {
      'version': served,
      'config': {'title': 'v$served'},
    });
  }

  Future<int> fetchesAfter(int after) async => (await stub.requests())
      .skip(after)
      .where((request) => request.path.contains(_path))
      .length;

  Future<int> launchAndCount() async {
    final after = await stub.requestCount();
    await device.launch();
    await stub.waitForRequest('session/init', after: after);
    await Future<void>.delayed(_window);
    await device.kill();
    return fetchesAfter(after);
  }

  test('The launch fetches the version session/init announces', () async {
    await stubLaunch(announced: 1, served: 1);

    expect(await launchAndCount(), 1);
  });

  test('An app without variables (rcmv 0) fetches nothing', () async {
    await stubLaunch(announced: 0, served: 1);

    expect(await launchAndCount(), 0);
  });

  test('A relaunch announcing the cached version fetches nothing', () async {
    await stubLaunch(announced: 1, served: 1);
    expect(await launchAndCount(), 1);

    expect(await launchAndCount(), 0);
  });

  test('A relaunch announcing a newer version refetches', () async {
    await stubLaunch(announced: 1, served: 1);
    expect(await launchAndCount(), 1);
    await stubLaunch(announced: 2, served: 2);

    expect(await launchAndCount(), 1);
  });

  // Control for the base URL test, which also installs over the app.
  test('Installing the same build over keeps the cache', () async {
    await stubLaunch(announced: 1, served: 1);
    expect(await launchAndCount(), 1);
    await device.installOver();

    expect(await launchAndCount(), 0);
  });

  test(
    'A new base URL drops the cache and fetches the same version again',
    () async {
      await stubLaunch(announced: 1, served: 1);
      expect(await launchAndCount(), 1);
      await device.installOver(alternate: true);

      final after = await stub.requestCount();
      await device.launch();
      final sessionInit = await stub.waitForRequest(
        'session/init',
        after: after,
      );
      expect(sessionInit.headers['host'], startsWith('localhost'));
      await stub.waitForRequest(_path, after: after);
    },
  );
}
