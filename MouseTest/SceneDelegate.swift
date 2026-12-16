import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        MouseCenter.shared.install()

        let window = UIWindow(windowScene: windowScene)
        window.backgroundColor = .black
        window.rootViewController = MouseTestViewController()
        self.window = window
        window.makeKeyAndVisible()

        let supportsIndirect = Bundle.main.object(forInfoDictionaryKey: "UIApplicationSupportsIndirectInputEvents") as? Bool ?? false
        MouseCenter.shared.log("SYS", "scene_connect", [
            ("session", session.configuration.name ?? "-"),
            ("scene", MouseCenter.sceneShape(windowScene)),
            ("supportsIndirectInputEvents", supportsIndirect ? "true" : "false"),
        ])
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        MouseCenter.shared.log("SYS", "app_active", [
            ("scene", MouseCenter.sceneShape(scene as? UIWindowScene)),
            ("locked", MouseCenter.lockIsLocked() ? "true" : "false"),
        ])
        MouseCenter.shared.attachAll(why: "app_active")
        MouseCenter.shared.pollInventory(force: true, why: "app_active")
        MouseCenter.shared.pointerLockCheck(trigger: "app_active")
    }

    func sceneWillResignActive(_ scene: UIScene) {
        MouseCenter.shared.log("SYS", "app_resign_active", [
            ("scene", MouseCenter.sceneShape(scene as? UIWindowScene)),
            ("locked", MouseCenter.lockIsLocked() ? "true" : "false"),
        ])
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        MouseCenter.shared.log("SYS", "app_foreground", [
            ("scene", MouseCenter.sceneShape(scene as? UIWindowScene)),
        ])
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        MouseCenter.shared.log("SYS", "app_background", [
            ("scene", MouseCenter.sceneShape(scene as? UIWindowScene)),
            ("locked", MouseCenter.lockIsLocked() ? "true" : "false"),
        ])
    }
}
