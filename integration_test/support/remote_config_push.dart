import 'dart:convert';

import 'package:netmera_flutter_sdk/Netmera.dart';

/// Hands a remote config silent push (pt 6, snt 3) to the SDK through the
/// plugin's FCM entry, as the demo's FirebaseMessaging handler does; `sdt`
/// carries the announced version. The entry does nothing on iOS.
void deliverRemoteConfigPush(int? version) {
  Netmera.onNetmeraFirebasePushMessageReceived('0000000000', {
    '_nm': jsonEncode({
      'pt': 6,
      'snt': 3,
      'pid': 'remote-config-${DateTime.now().microsecondsSinceEpoch}',
      if (version != null) 'sdt': jsonEncode({'rcmv': version}),
    }),
  });
}
