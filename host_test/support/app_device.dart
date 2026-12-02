import 'dart:convert';
import 'dart:io';

const _appId = 'com.netmera.demo.flutter';

enum LocationPermission { whenInUse, always }

typedef Coordinate = ({double latitude, double longitude});

/// Controls the demo app from the host, the way XCUITest drives an app from
/// outside its process. These tests restart the app or change its permissions
/// before launch, which a test running inside the app cannot do.
///
/// `tool/run_integration_tests.sh` builds the app and passes the device id and
/// app path as dart-defines.
abstract class AppDevice {
  factory AppDevice.fromEnvironment() {
    const device = String.fromEnvironment('HOST_TEST_DEVICE');
    const app = String.fromEnvironment('HOST_TEST_APP');
    const alternateApp = String.fromEnvironment('HOST_TEST_ALTERNATE_APP');
    if (device.isEmpty || app.isEmpty || alternateApp.isEmpty) {
      throw StateError(
        'Run through tool/run_integration_tests.sh <device-id> host_test',
      );
    }
    return app.endsWith('.apk')
        ? _AndroidDevice(device, app, alternateApp)
        : _IosSimulator(device, app, alternateApp);
  }

  bool get isIos;

  /// Removes the app with its data and installs it again.
  Future<void> installClean();

  /// Installs the app over the current one and keeps its data, like an
  /// update. [alternate] is the build whose base URL is
  /// `tool/run_integration_tests.sh`'s alternate URL.
  Future<void> installOver({bool alternate = false});

  Future<void> grantPushPermission();

  /// Turns notifications off, as a user would in Settings.
  Future<void> revokePushPermission();

  /// Works before launch and, like a change in Settings, while the app runs.
  Future<void> grantLocation(LocationPermission permission);

  Future<void> revokeLocation();

  Future<void> setLocation(Coordinate location);

  /// Moves the device from [from] to [to] at driving speed. iOS region
  /// monitoring reacts to this, not reliably to a jump; on Android it sets
  /// [to], which callers repeat while GMS samples the location.
  Future<void> moveAlongRoute(Coordinate from, Coordinate to);

  /// Undoes what [setLocation] changed on the device.
  Future<void> resetLocation();

  Future<void> launch();

  Future<void> kill();

  /// Ends the process of the app in the background, as the system does for
  /// an app it needs the memory of. Android does not deliver FCM messages to
  /// an app [kill] force-stopped.
  Future<void> endInBackground();

  Future<void> sendToBackground();

  /// Delivers a Netmera push with the [netmera] payload (`_nm`). Android gets
  /// it as an FCM message through the debug build's TestFcmReceiver, which
  /// passes it to the Firebase Messaging plugin as Google Play services
  /// would; the iOS simulator gets an APNs payload through `simctl push`.
  /// [mutableContent] is iOS only.
  Future<void> receivePush(
    Map<String, Object?> netmera, {
    required String title,
    bool mutableContent = false,
  });

  /// Android only: whether the app shows a notification titled [title].
  Future<bool> showsNotification(String title);

  /// Brings the running app back without restarting it.
  Future<void> bringToForeground();
}

class _AndroidDevice implements AppDevice {
  _AndroidDevice(this.serial, this.apk, this.alternateApk);

  final String serial;
  final String apk;
  final String alternateApk;

  @override
  bool get isIos => false;

  @override
  Future<void> installClean() async {
    await _adb(['uninstall', _appId], check: false);
    await _adb(['install', apk]);
  }

  @override
  Future<void> installOver({bool alternate = false}) =>
      _adb(['install', '-r', alternate ? alternateApk : apk]);

  @override
  Future<void> grantPushPermission() =>
      _adb(['shell', 'pm', 'grant', _appId, _postNotifications]);

  // Revoking a runtime permission also stops the app.
  @override
  Future<void> revokePushPermission() =>
      _adb(['shell', 'pm', 'revoke', _appId, _postNotifications]);

  static const _postNotifications = 'android.permission.POST_NOTIFICATIONS';

  @override
  Future<void> grantLocation(LocationPermission permission) async {
    for (final name in _locationPermissions(permission)) {
      await _adb(['shell', 'pm', 'grant', _appId, name]);
    }
  }

  @override
  Future<void> revokeLocation() async {
    for (final name in _locationPermissions(LocationPermission.always)) {
      await _adb(['shell', 'pm', 'revoke', _appId, name]);
    }
  }

  static List<String> _locationPermissions(LocationPermission permission) => [
    'android.permission.ACCESS_FINE_LOCATION',
    'android.permission.ACCESS_COARSE_LOCATION',
    if (permission == LocationPermission.always)
      'android.permission.ACCESS_BACKGROUND_LOCATION',
  ];

  // A platform test provider, the same one android-demo's MockLocationProvider
  // uses; GMS picks it up.
  @override
  Future<void> setLocation(Coordinate location) async {
    if (!_testProviderAdded) {
      await _adb([
        'shell',
        'appops',
        'set',
        'com.android.shell',
        'android:mock_location',
        'allow',
      ]);
      await _location(['add-test-provider', 'gps'], check: false);
      await _location(['set-test-provider-enabled', 'gps', 'true']);
      _testProviderAdded = true;
    }
    await _location([
      'set-test-provider-location',
      'gps',
      '--location',
      '${location.latitude},${location.longitude}',
      '--accuracy',
      '5',
    ]);
  }

  @override
  Future<void> moveAlongRoute(Coordinate from, Coordinate to) =>
      setLocation(to);

  var _testProviderAdded = false;

  @override
  Future<void> resetLocation() async {
    _testProviderAdded = false;
    await _location(['remove-test-provider', 'gps'], check: false);
    await _adb([
      'shell',
      'appops',
      'set',
      'com.android.shell',
      'android:mock_location',
      'default',
    ]);
  }

  Future<void> _location(List<String> args, {bool check = true}) =>
      _adb(['shell', 'cmd', 'location', 'providers', ...args], check: check);

  // The app has a second launcher activity (NetmeraConfigActivity), so the
  // main one is named.
  @override
  Future<void> launch() => _adb([
    'shell',
    'am',
    'start',
    '-a',
    'android.intent.action.MAIN',
    '-c',
    'android.intent.category.LAUNCHER',
    '-n',
    '$_appId/.MainActivity',
  ]);

  @override
  Future<void> kill() => _adb(['shell', 'am', 'force-stop', _appId]);

  @override
  Future<void> endInBackground() async {
    await sendToBackground();
    // Ends the process without marking the app stopped. `am kill` skips a
    // process that has just left the foreground.
    final pid = await _adbOutput(['shell', 'pidof', _appId]);
    await _adb(['shell', 'run-as', _appId, 'kill', '-9', pid]);
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (await _isRunning()) {
      if (DateTime.now().isAfter(deadline)) {
        throw StateError('The app process did not end');
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }

  Future<bool> _isRunning() async =>
      (await _adbOutput(['shell', 'pidof', _appId], check: false)).isNotEmpty;

  @override
  Future<void> sendToBackground() =>
      _adb(['shell', 'input', 'keyevent', 'KEYCODE_HOME']);

  @override
  Future<void> receivePush(
    Map<String, Object?> netmera, {
    required String title,
    bool mutableContent = false,
  }) {
    final nm = {
      ...netmera,
      'ps': {'ctitle': title, 'ctext': 'Body'},
    };
    return _adb([
      'shell',
      'am',
      'broadcast',
      '-n',
      '$_appId/.TestFcmReceiver',
      '--es',
      'from',
      '0000000000',
      '--es',
      'google.message_id',
      '${DateTime.now().microsecondsSinceEpoch}',
      '--es',
      '_nm',
      "'${jsonEncode(nm).replaceAll("'", r"'\''")}'",
    ]);
  }

  @override
  Future<bool> showsNotification(String title) async => (await _adbOutput([
    'shell',
    'dumpsys',
    'notification',
    '--noredact',
  ])).contains('android.title=String ($title)');

  // The launcher intent resumes the existing singleTask activity.
  @override
  Future<void> bringToForeground() => launch();

  // The adb the script set up `adb reverse` with; another adb version would
  // restart the server and drop the mapping.
  Future<void> _adb(List<String> args, {bool check = true}) =>
      _adbOutput(args, check: check);

  Future<String> _adbOutput(List<String> args, {bool check = true}) => _run(
    const String.fromEnvironment('HOST_TEST_ADB', defaultValue: 'adb'),
    ['-s', serial, ...args],
    check: check,
  );
}

class _IosSimulator implements AppDevice {
  _IosSimulator(this.udid, this.app, this.alternateApp);

  final String udid;
  final String app;
  final String alternateApp;

  @override
  bool get isIos => true;

  @override
  Future<void> installClean() async {
    await _simctl(['uninstall', udid, _appId], check: false);
    await _simctl(['install', udid, app]);
  }

  @override
  Future<void> installOver({bool alternate = false}) =>
      _simctl(['install', udid, alternate ? alternateApp : app]);

  // simctl privacy has no notification service; applesimutils (also used by
  // Detox) writes the permission and restarts SpringBoard.
  @override
  Future<void> grantPushPermission() => _setNotifications('YES');

  @override
  Future<void> revokePushPermission() => _setNotifications('NO');

  Future<void> _setNotifications(String value) => _run('applesimutils', [
    '--byId',
    udid,
    '--bundle',
    _appId,
    '--setPermissions',
    'notifications=$value',
  ], check: true);

  @override
  Future<void> grantLocation(LocationPermission permission) => _simctl([
    'privacy',
    udid,
    'grant',
    permission == LocationPermission.always ? 'location-always' : 'location',
    _appId,
  ]);

  @override
  Future<void> revokeLocation() =>
      _simctl(['privacy', udid, 'revoke', 'location-always', _appId]);

  @override
  Future<void> setLocation(Coordinate location) => _simctl([
    'location',
    udid,
    'set',
    '${location.latitude},${location.longitude}',
  ]);

  @override
  Future<void> moveAlongRoute(Coordinate from, Coordinate to) => _simctl([
    'location',
    udid,
    'start',
    '--speed=150',
    '${from.latitude},${from.longitude}',
    '${to.latitude},${to.longitude}',
  ]);

  @override
  Future<void> resetLocation() => _simctl(['location', udid, 'clear']);

  @override
  Future<void> launch() => _simctl(['launch', udid, _appId]);

  @override
  Future<void> kill() => _simctl(['terminate', udid, _appId], check: false);

  @override
  Future<void> endInBackground() async {
    await sendToBackground();
    await kill();
  }

  @override
  Future<void> sendToBackground() =>
      _simctl(['launch', udid, 'com.apple.Preferences']);

  @override
  Future<void> receivePush(
    Map<String, Object?> netmera, {
    required String title,
    bool mutableContent = false,
  }) async {
    final directory = await Directory.systemTemp.createTemp('push');
    try {
      final file = File('${directory.path}/push.apns')
        ..writeAsStringSync(
          jsonEncode({
            'aps': {
              'alert': {'title': title, 'body': 'Body'},
              if (mutableContent) 'mutable-content': 1,
            },
            '_nm': netmera,
          }),
        );
      await _simctl(['push', udid, _appId, file.path]);
    } finally {
      await directory.delete(recursive: true);
    }
  }

  @override
  Future<bool> showsNotification(String title) => throw UnsupportedError(
    'simctl cannot read the notifications a simulator shows',
  );

  // Without --terminate-running-process, simctl only activates a running app.
  @override
  Future<void> bringToForeground() => launch();

  Future<void> _simctl(List<String> args, {bool check = true}) =>
      _run('xcrun', ['simctl', ...args], check: check);
}

Future<String> _run(
  String executable,
  List<String> args, {
  required bool check,
}) async {
  final result = await Process.run(executable, args);
  if (check && result.exitCode != 0) {
    throw ProcessException(
      executable,
      args,
      '${result.stdout}${result.stderr}',
      result.exitCode,
    );
  }
  return (result.stdout as String).trim();
}
