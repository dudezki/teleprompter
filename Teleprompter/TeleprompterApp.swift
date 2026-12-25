import SwiftData
import SwiftUI

@main
struct TeleprompterApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup { ScriptsView() }
            .modelContainer(for: Script.self)
    }
}

/// Holds the interface still while a video is being recorded.
final class AppDelegate: NSObject, UIApplicationDelegate {
    private static var lockedMask: UIInterfaceOrientationMask?

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.lockedMask ?? .allButUpsideDown
    }

    static func lockOrientation(_ locked: Bool) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        if locked, let orientation = scene?.effectiveGeometry.interfaceOrientation {
            lockedMask = switch orientation {
            case .landscapeLeft: .landscapeLeft
            case .landscapeRight: .landscapeRight
            default: .portrait
            }
        } else {
            lockedMask = nil
        }
        var controller = scene?.keyWindow?.rootViewController
        while let current = controller {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            controller = current.presentedViewController
        }
    }
}
