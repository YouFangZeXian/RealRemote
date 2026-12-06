import CloudKit
import PinnaceProtocol
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    application.registerForRemoteNotifications()
    return true
  }

  func application(
    _ application: UIApplication,
    didReceiveRemoteNotification userInfo: [AnyHashable: Any]
  ) async -> UIBackgroundFetchResult {
    if CKNotification(fromRemoteNotificationDictionary: userInfo) != nil {
      CloudKitMailbox.postPush()
      return .newData
    }
    return .noData
  }
}
