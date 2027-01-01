import MindboxNotifications
import UIKit
import UserNotifications

@main
final class App: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let request = UNNotificationRequest(identifier: "push", content: UNMutableNotificationContent(), trigger: nil)
        MindboxNotificationService().didReceive(request) { _ in }
        return true
    }
}
