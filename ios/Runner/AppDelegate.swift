///
/// Copyright (c) 2026 Netmera Research.
///

import UIKit
import Flutter
import netmera_flutter_sdk
import NetmeraCore
import NetmeraNotification

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {

    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        
        // Add it if you are using Firebase.
        UNUserNotificationCenter.current().delegate = self

        initializeNetmera()
        FNetmera.setPushDelegate(self)

        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }
    
    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
      GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
      PushHistoryBridge.shared.attach(to: engineBridge.applicationRegistrar.messenger())
    }
    
    // Add it if you are using Firebase.
    @available(iOS 10.0, *)
    override func userNotificationCenter(
      _ center: UNUserNotificationCenter,
      willPresent notification: UNNotification,
      withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        PushHistoryBridge.shared.record(notification, source: .willPresent)
        if #available(iOS 14, *) {
          completionHandler([.banner, .list, .badge, .sound])
        } else {
          completionHandler([.alert, .badge, .sound])
        }
    }

    override func userNotificationCenter(
      _ center: UNUserNotificationCenter,
      didReceive response: UNNotificationResponse,
      withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        PushHistoryBridge.shared.record(response.notification, source: .didReceiveResponse)
        super.userNotificationCenter(center, didReceive: response, withCompletionHandler: completionHandler)
    }

    override func application(
      _ application: UIApplication,
      didReceiveRemoteNotification userInfo: [AnyHashable: Any],
      fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        PushHistoryBridge.shared.record(userInfo: userInfo, source: .remoteNotification)
        super.application(application, didReceiveRemoteNotification: userInfo, fetchCompletionHandler: completionHandler)
    }
    
    private func initializeNetmera() {
        // Netmera config from iOS Settings (Config/NetmeraConfigProvider)
        NetmeraConfigProvider.registerSettingsBundleDefaults()
        let (apiKey, baseUrl) = NetmeraConfigProvider.configFromSettings()
        
        let netmeraParams = NetmeraParams(apiKey: apiKey, baseUrl: baseUrl, appGroupName: "group.com.netmera.demo.flutter")
        FNetmera.initialize(params: netmeraParams)
    }
}

extension AppDelegate: NetmeraPushDelegate {
    func urlOpeningDecision(for url: URL, push: NetmeraBasePush) -> PushDelegateDecision {
        return .sdkHandles
    }
    
    func openURL(_ url: URL, for push: NetmeraBasePush) {
        FNetmera.openURL(url: url, forPushObject: push)
    }
}
