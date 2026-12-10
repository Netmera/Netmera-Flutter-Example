//
//  PushHistoryBridge.swift
//  Runner
//
//  Copyright © 2026 Netmera Research. All rights reserved.
//

import Flutter
import UIKit
import UserNotifications

/// App-side front door to `PushHistoryStore`, and the Dart Push History page's channel to it.
///
/// Native hooks (willPresent, didReceive response, didReceiveRemoteNotification) record here directly;
/// the service extension writes to the store itself. The SDK's didReceive / didOpen are delivered to Dart
/// by the Netmera plugin, so Dart records those through the channel. The plugin queues them until Dart is
/// up, so after a cold start their time and app state are those of the channel call, not of the SDK event.
final class PushHistoryBridge {
  static let shared = PushHistoryBridge()

  private static let channelName = "netmera_demo/push_history"

  private let store: PushHistoryStore
  private var channel: FlutterMethodChannel?
  private var observer: NSObjectProtocol?

  init(store: PushHistoryStore = .shared) {
    self.store = store
  }

  func attach(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
    if let observer {
      NotificationCenter.default.removeObserver(observer)
    }
    observer = NotificationCenter.default.addObserver(
      forName: PushHistoryStore.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.channel?.invokeMethod("changed", arguments: nil)
    }
  }

  // MARK: - Recording

  func record(_ notification: UNNotification, source: PushHistoryEntry.Source) {
    store.record(
      userInfo: notification.request.content.userInfo,
      source: source,
      appState: Self.currentAppState,
      requestIdentifier: notification.request.identifier
    )
  }

  func record(userInfo: [AnyHashable: Any], source: PushHistoryEntry.Source) {
    store.record(userInfo: userInfo, source: source, appState: Self.currentAppState)
  }

  // MARK: - Channel

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "entries":
      result(store.entries().map(Self.dartValue))
    case "recordSdkPush":
      guard
        let payloadJSON = args?["payloadJSON"] as? String,
        let source = (args?["source"] as? String).flatMap(PushHistoryEntry.Source.init(rawValue:)),
        source == .sdkDidReceive || source == .sdkDidOpen
      else {
        result(FlutterError(code: "bad_args", message: "payloadJSON and an SDK source are required", details: nil))
        return
      }
      let entry = store.record(payloadJSON: payloadJSON, source: source, appState: Self.currentAppState)
      result(entry.map { ["id": $0.id, "contentKey": $0.contentKey] })
    case "remove":
      guard let id = args?["id"] as? String else {
        result(FlutterError(code: "bad_args", message: "id is required", details: nil))
        return
      }
      store.remove(id: id)
      result(nil)
    case "clear":
      store.removeAll()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func dartValue(_ entry: PushHistoryEntry) -> [String: Any] {
    [
      "id": entry.id,
      "contentKey": entry.contentKey,
      "requestIdentifier": entry.requestIdentifier as Any,
      "title": entry.title as Any,
      "body": entry.body as Any,
      "receivedAt": millis(entry.receivedAt),
      "receivedInForeground": entry.receivedInForeground,
      "wasOpened": entry.wasOpened,
      "savedFrom": entry.savedFrom.label,
      "savedFromShort": entry.savedFrom.shortLabel,
      "sources": entry.sources.map(\.label),
      "payloadJSON": entry.payloadJSON,
      "payloadSource": entry.payloadSource.label,
      "isRawPayload": entry.payloadSource.isRawPayload,
      "observations": entry.observations.map {
        ["time": millis($0.date), "source": $0.source.label, "appState": $0.appState.rawValue]
      },
    ]
  }

  private static func millis(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1000).rounded())
  }

  private static var currentAppState: PushHistoryEntry.AppState {
    let read: () -> PushHistoryEntry.AppState = {
      switch UIApplication.shared.applicationState {
      case .active: return .active
      case .inactive: return .inactive
      case .background: return .background
      @unknown default: return .unknown
      }
    }
    return Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
  }
}
