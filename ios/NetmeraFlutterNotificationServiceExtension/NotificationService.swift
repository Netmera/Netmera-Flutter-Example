//
//  NotificationService.swift
//  NetmeraFlutterNotificationServiceExtension
//
//  Created by Netmera Research on 14.07.2022.
//

// Add this class to receive Media Push
import UserNotifications
import NetmeraNotificationServiceExtension

class NotificationService: NotificationServiceExtension {
  override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
    // Persist to the shared push history (App Group) — covers pushes that arrive while the app is killed.
    PushHistoryStore.shared.recordFromExtension(
      userInfo: request.content.userInfo,
      requestIdentifier: request.identifier
    )
    super.didReceive(request, withContentHandler: contentHandler)
  }

  override func serviceExtensionTimeWillExpire() {
    super.serviceExtensionTimeWillExpire()
  }
}
