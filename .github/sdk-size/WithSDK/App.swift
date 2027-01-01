import Mindbox
import UIKit

@main
final class App: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        if let configuration = try? MBConfiguration(endpoint: "app", domain: "example.com") {
            Mindbox.shared.initialization(configuration: configuration)
        }
        Mindbox.shared.track(.launch(options))
        return true
    }
}
