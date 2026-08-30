import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        true
    }

    /// Routes each scene to its delegate. The names must match the
    /// configurations declared in `UIApplicationSceneManifest`.
    func application(_ application: UIApplication,
                     configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if session.role == .templateApplication {
            return UISceneConfiguration(name: "CarPlay", sessionRole: session.role)
        }
        return UISceneConfiguration(name: "Phone", sessionRole: session.role)
    }
}
