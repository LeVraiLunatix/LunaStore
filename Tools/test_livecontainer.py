import plistlib, shutil, tempfile, unittest
from pathlib import Path

import livecontainer as lc

SOURCE = Path(__file__).resolve().parent.parent / "ThirdParty" / "LiveContainer"


def bundle(root, info, files):
    root.mkdir(parents=True)
    lc.write(root / "Info.plist", info)
    for name, value in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(value, dict):
            lc.write(path, value)
        else:
            path.write_bytes(value)


class LiveContainerTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)

    @unittest.skipUnless((SOURCE / "LiveContainer").exists(), "submodule not checked out")
    def test_the_pinned_source_still_takes_the_changes(self):
        copy = self.folder / "lc"
        views = "LiveContainerSwiftUI/Views/"
        opens = ["Utilities/ViewExtensions.swift", "Utilities/LCUtils.m",
                 "Views/AppList/AppSettings/LCAppSettingsView.swift"]
        for part in [*("LiveContainerSwiftUI/" + name for name in opens), "LiveContainer/LCBootstrap.m", "LiveContainerSwiftUI/App/LiveContainerSwiftUIApp.swift",
                     views + "LCTabView.swift", views + "AppList/LCAppListView.swift",
                     views + "LCAltStoreSourcesView.swift", views + "Settings/LCSettingsView.swift",
                     "Resources/Assets.xcassets/AppIcon.appiconset/Contents.json"]:
            (copy / part).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(SOURCE / part, copy / part)
        icon = self.folder / "AppIcon.appiconset"
        icon.mkdir()
        (icon / "Luna.png").write_bytes(b"icon")
        lc.prepare(copy, icon)
        # Nothing may present from a root that already presents LiveContainer itself.
        for name in opens:
            text = (copy / "LiveContainerSwiftUI" / name).read_text(encoding="utf-8")
            self.assertNotIn("rootViewController?.present(", text)
            self.assertNotIn("rootViewController.present(", text)
            self.assertIn("lunaTop" if name.endswith("swift") else "rootVC.presentedViewController", text)
        read = lambda name: (copy / views / name).read_text(encoding="utf-8")
        self.assertNotIn("LCTweaksView", read("LCTabView.swift"))
        self.assertIn("selectedTab = .sources", read("AppList/LCAppListView.swift"))
        settings = read("Settings/LCSettingsView.swift")
        for kept in ["LCJITLessDiagnoseView()", "$silentSwitchApp", "isHiddenAppUnlocked", "LCStorageManagementView()"]:
            self.assertIn(kept, settings)
        for gone in ["$dynamicColors", "openGitHub2()\n", "LCMultiLCManagementView"]:
            self.assertNotIn(gone, settings.split("var body: some View")[1].split(".navigationBarTitle")[0])
        self.assertIn("LunaStoreUI", (copy / "LiveContainer/LCBootstrap.m").read_text(encoding="utf-8"))
        self.assertTrue((copy / "LiveContainerSwiftUI/LunaContainer.swift").exists())
        self.assertTrue((copy / "Resources/Assets.xcassets/AppIcon.appiconset/Luna.png").exists())

    def test_merge_keeps_both_apps(self):
        common = {"CFBundleIdentifier": "app.test.lunastore", "CFBundleShortVersionString": "2.2",
                  "CFBundleVersion": "40", "MinimumOSVersion": "26.0"}
        store = self.folder / "LunaStore.app"
        bundle(store, common | {"CFBundleExecutable": "LunaStore", "CFBundleName": "LunaStore",
                                "NSCameraUsageDescription": "QR.", "UIBackgroundModes": ["fetch"],
                                "LSSupportsOpeningDocumentsInPlace": False},
               {"LunaStore": b"ui", "Assets.car": b"ours", "licence.txt": b"text",
                "fr.lproj/Localizable.strings": {"Home": "Accueil"}})
        host = self.folder / "LiveContainer.app"
        bundle(host, common | {"CFBundleExecutable": "LiveContainer", "CFBundleName": "LiveContainer",
                               "CFBundleDisplayName": "LiveContainer", "MinimumOSVersion": "15.0",
                               "NSCameraUsageDescription": "Guest.", "UIBackgroundModes": ["audio"],
                               "LSSupportsOpeningDocumentsInPlace": True},
               {"LiveContainer": b"host", "Assets.car": b"theirs",
                "fr.lproj/Localizable.strings": {"lc.apps": "Apps"}})
        bundle(host / "PlugIns" / "LiveProcess.appex", common | {
            "CFBundleIdentifier": "app.test.lunastore.LiveProcess", "CFBundleVersion": "3.8.0"}, {})
        result = self.folder / "result.app"
        lc.merge(store, host, result)
        info = lc.read(result / "Info.plist")
        self.assertEqual([info["CFBundleExecutable"], info["CFBundleDisplayName"], info["MinimumOSVersion"]],
                         ["LiveContainer", "LunaStore", "26.0"])
        self.assertEqual(info["UIBackgroundModes"], ["audio", "fetch"])
        self.assertTrue(info["LSSupportsOpeningDocumentsInPlace"])
        self.assertEqual(info["NSCameraUsageDescription"], "QR. Guest.")
        self.assertEqual((result / "Assets.car").read_bytes(), b"theirs")
        self.assertEqual((result / "Frameworks/LunaStoreUI.framework/LunaStoreUI").read_bytes(), b"ui")
        self.assertEqual(lc.read(result / "fr.lproj/Localizable.strings"), {"lc.apps": "Apps", "Home": "Accueil"})
        self.assertEqual(lc.read(result / "PlugIns/LiveProcess.appex/Info.plist")["CFBundleVersion"], "40")


if __name__ == "__main__":
    unittest.main()
