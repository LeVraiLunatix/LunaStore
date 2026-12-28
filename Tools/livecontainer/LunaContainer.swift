import SwiftUI
import UIKit

// LunaStore's addition to LiveContainer, copied into LiveContainerSwiftUI at build time.
// LunaStore is built apart and finds this class by its name.
@objc(LunaContainer) public final class LunaContainer: NSObject {
    @MainActor private static var prepared = false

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
