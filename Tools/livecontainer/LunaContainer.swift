import SwiftUI
import UIKit

// LunaStore's addition to LiveContainer, copied into LiveContainerSwiftUI at build time.
// LunaStore is built apart and finds this class by its name.
@objc(LunaContainer) public final class LunaContainer: NSObject {
    @MainActor private static var prepared = false

    /// A livecontainer:// link sent to LunaStore: home screen shortcuts, the share sheet.
    /// Kept in the model until the screens show and read it, as LCTabView.dispatchURL does.
    @MainActor @objc public static func open(_ url: NSURL) {
        let tabs: [String: LCTabIdentifier] = ["livecontainer-launch": .apps, "install": .apps,
            "open-web-page": .apps, "open-url": .apps, "certificate": .settings, "source": .sources]
        guard let tab = url.host.flatMap({ tabs[$0.lowercased()] }) else { return }
        DataManager.shared.model.selectedTab = tab
        DataManager.shared.model.deepLink = url as URL
    }

    /// LiveContainer's own screens.
    @MainActor @objc public static func viewController() -> UIViewController {
        if !prepared {
            prepared = true
            // What LiveContainer does when it launches. Once only: it swaps method implementations.
            _ = AppDelegate().application(UIApplication.shared, didFinishLaunchingWithOptions: nil)
        }
        // Its initializer is what reads the apps and folders from disk.
        let app = LiveContainerSwiftUIApp()
        return UIHostingController(rootView: LunaContainerRoot(dataFolders: app.appDataFolderNames,
                                                               tweakFolders: app.tweakFolderNames))
    }
}

extension UIViewController {
    /// The screen on top. LiveContainer presents from the window's root, but here the root already
    /// presents LiveContainer, and UIKit silently ignores a second presentation from it.
    var lunaTop: UIViewController {
        if let next = presentedViewController, !next.isBeingDismissed { return next.lunaTop }
        return self
    }
}

private struct LunaContainerRoot: View {
    @State var dataFolders: [String]
    @State var tweakFolders: [String]
    @StateObject private var scene = SceneDelegate()

    var body: some View {
        LCTabView(appDataFolderNames: $dataFolders, tweakFolderNames: $tweakFolders)
            .environmentObject(DataManager.shared.model)
            .environmentObject(LCAppSortManager.shared)
            .environmentObject(scene)
            .onAppear {
                scene.window = UIApplication.shared.connectedScenes
                    .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            }
    }
}
