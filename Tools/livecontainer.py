"""Builds LiveContainer (AGPL-3.0) into LunaStore.

    python Tools/livecontainer.py prepare <copy of LiveContainer> <LunaStore AppIcon.appiconset>
    python Tools/livecontainer.py merge <LunaStore.app> <LiveContainer.app> <result.app>

LiveContainer keeps its executable and frameworks. LunaStore joins them as one more framework
and is the first screen.
"""
import plistlib, shutil, sys
from pathlib import Path

SWIFT = Path(__file__).resolve().parent / "livecontainer" / "LunaContainer.swift"
UI = """    int (*LiveContainerSwiftUIMain)(void) = dlsym(LiveContainerSwiftUIHandle, "main");
    return LiveContainerSwiftUIMain();
"""
STORE = """    // Changed by LunaStore: the store is the first screen, these screens open from inside it.
    void *lunaStore = dlopen("@executable_path/Frameworks/LunaStoreUI.framework/LunaStoreUI", RTLD_LAZY);
    NSCAssert(lunaStore, @"%s", dlerror());
    int (*lunaStoreMain)(void) = dlsym(lunaStore, "main");
    return lunaStoreMain();
"""
ADAPTOR = "    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate\n"
# Values of LiveContainer's Info.plist that its own code reads.
KEPT = {"CFBundleExecutable", "CFBundleURLTypes", "CFBundleIcons", "CFBundleIcons~ipad", "CFBundleIconName",
        "LSSupportsOpeningDocumentsInPlace"}


def replace(path, old, new):
    text = path.read_text(encoding="utf-8")
    assert text.count(old) == 1, f"{path.name}: expected one {old!r}, found {text.count(old)}"
    path.write_text(text.replace(old, new), encoding="utf-8")


# One screen, the apps: no tab bar, sources and settings open over it, and only the settings that
# matter inside LunaStore. Each cut is (from, up to, put instead).
SEARCH = """        .apply {
            if #available(iOS 19.0, *), SharedModel.isLiquidGlassSearchEnabled {
                $0
            } else {
                $0.searchable(text: $searchContext.query)
            }
        }
"""
SHEETS = """        appListView
        .sheet(isPresented: covering(.sources)) { sourcesView }
        .sheet(isPresented: covering(.settings)) { LCSettingsView(appDataFolderNames: $appDataFolderNames) }
"""
COVERING = """    private func covering(_ screen: LCTabIdentifier) -> Binding<Bool> {
        Binding(get: { sharedModel.selectedTab == screen }, set: { if !$0 { sharedModel.selectedTab = .apps } })
    }

"""
BUTTONS = """                    Button("lc.tabView.sources".loc, systemImage: "books.vertical") { sharedModel.selectedTab = .sources }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("lc.tabView.settings".loc, systemImage: "gearshape") { sharedModel.selectedTab = .settings }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    """
DIAGNOSE = """                Section {
                    NavigationLink {
                        LCJITLessDiagnoseView()
                    } label: {
                        Text("lc.settings.jitlessDiagnose".loc)
                    }
                }

"""
SETTINGS = [
    # Certificate import and second LiveContainer: LunaStore hands the certificate over itself.
    ("""                if sharedModel.multiLCStatus != 2 {
                    Section{
                        if !certificateDataFound {""", """                if #available(iOS 16.1, *) {
                    Section {""", DIAGNOSE),
    ("""                Section{
                    Toggle(isOn: $dynamicColors)""", """                Section {
                    Toggle(isOn: $silentSwitchApp)""", ""),
    ("""                Section {
                    Toggle(isOn: $silentOpenWebPage)""", "                if sharedModel.isHiddenAppUnlocked {", ""),
    ("""                Section {
                    Button {
                        clearNotifications()""", """                Section {
                    if sharedModel.multiLCStatus != 2 {""", ""),
    # LiveContainer's social links. LunaStore's licence screen credits it.
    ("""                Section {
                    HStack {
                        Image("GitHub")
                        Button("LiveContainer/LiveContainer")""", "                VStack{", ""),
]


def swap(path, start, end, new):
    """Replaces what runs from `start` up to `end`, keeping `end`."""
    text = path.read_text(encoding="utf-8")
    assert text.count(start) == 1, f"{path.name}: expected one {start!r}, found {text.count(start)}"
    first = text.index(start)
    last = text.index(end, first + len(start))
    path.write_text(text[:first] + new + text[last:], encoding="utf-8")


def one_screen(views):
    tabs = views / "LCTabView.swift"
    swap(tabs, "        Group {\n            if #available(iOS 19.0, *)", "        .downloadAlert(", SHEETS)
    replace(tabs, "    var body: some View {\n", COVERING + "    var body: some View {\n")
    apps = views / "AppList" / "LCAppListView.swift"
    swap(apps, "                    if(UserDefaults.sideStoreExist()) {", "Menu {\n                        Picker(\"Sort by\"", BUTTONS)
    sources = views / "LCAltStoreSourcesView.swift"
    for path in (apps, sources):
        # The search tab is gone with the others.
        replace(path, SEARCH, "        .searchable(text: $searchContext.query)\n")
    for cut in SETTINGS:
        swap(views / "Settings" / "LCSettingsView.swift", *cut)


def present_from_top(ui):
    """Every window LiveContainer opens through UIKit: file picker, text prompt, multitask."""
    extensions = ui / "Utilities" / "ViewExtensions.swift"
    for name in ["controller", "alertController"]:
        replace(extensions, f"rootViewController?.present({name},", f"rootViewController?.lunaTop.present({name},")
    replace(ui / "Views" / "AppList" / "AppSettings" / "LCAppSettingsView.swift",
            "rootViewController.present(picker,", "rootViewController.lunaTop.present(picker,")
    utils = ui / "Utilities" / "LCUtils.m"
    line = "keyWindow.rootViewController;\n"
    replace(utils, line, line + "        while (rootVC.presentedViewController && !rootVC.presentedViewController.isBeingDismissed)"
                               " rootVC = rootVC.presentedViewController;\n")


def prepare(source, icon):
    replace(source / "LiveContainer" / "LCBootstrap.m", UI, STORE)
    # Its App is only read for what it loads, LunaStore's is the one that runs.
    replace(source / "LiveContainerSwiftUI" / "App" / "LiveContainerSwiftUIApp.swift", ADAPTOR, "")
    shutil.copy(SWIFT, source / "LiveContainerSwiftUI" / SWIFT.name)
    one_screen(source / "LiveContainerSwiftUI" / "Views")
    present_from_top(source / "LiveContainerSwiftUI")
    target = source / "Resources" / "Assets.xcassets" / "AppIcon.appiconset"
    shutil.rmtree(target)
    shutil.copytree(icon, target)


def read(path):
    return plistlib.loads(path.read_bytes())


def write(path, value):
    path.write_bytes(plistlib.dumps(value, fmt=plistlib.FMT_BINARY))


def merge_info(host, store):
    info = dict(host)
    for key, value in store.items():
        old = info.get(key)
        if key in KEPT:
            continue
        if key.endswith("UsageDescription") and old:
            info[key] = f"{value} {old}"
        elif isinstance(old, list):
            info[key] = old + [item for item in value if item not in old]
        elif isinstance(old, dict):
            info[key] = old | value
        else:
            info[key] = value
    info["CFBundleDisplayName"] = store.get("CFBundleDisplayName", store["CFBundleName"])
    return info


def merge(store, host, result):
    shutil.copytree(host, result)
    ours = read(store / "Info.plist")
    info = merge_info(read(result / "Info.plist"), ours)
    write(result / "Info.plist", info)
    for table in result.glob("*.lproj/InfoPlist.strings"):
        names = read(table)
        names.pop("CFBundleDisplayName", None)
        names.pop("CFBundleName", None)
        write(table, names)

    framework = result / "Frameworks" / "LunaStoreUI.framework"
    framework.mkdir(parents=True)
    shutil.copy2(store / ours["CFBundleExecutable"], framework / "LunaStoreUI")
    write(framework / "Info.plist", {
        "CFBundleExecutable": "LunaStoreUI", "CFBundleIdentifier": "app.lunastore.ui",
        "CFBundleName": "LunaStoreUI", "CFBundlePackageType": "FMWK",
        "CFBundleShortVersionString": ours["CFBundleShortVersionString"],
        "CFBundleVersion": ours["CFBundleVersion"], "MinimumOSVersion": ours["MinimumOSVersion"]})

    skip = {"Info.plist", ours["CFBundleExecutable"], "Assets.car", "PkgInfo", "_CodeSignature",
            "embedded.mobileprovision"}
    for item in store.iterdir():
        if item.name in skip or item.name.startswith("AppIcon"):
            continue
        target = result / item.name
        if item.suffix == ".lproj":
            assert all(file.suffix == ".strings" for file in item.iterdir()), f"unexpected file in {item.name}"
            target.mkdir(exist_ok=True)
            for table in item.iterdir():
                old = read(target / table.name) if (target / table.name).exists() else {}
                write(target / table.name, old | read(table))
            continue
        assert not target.exists(), f"{item.name} is in both apps"
        (shutil.copytree if item.is_dir() else shutil.copy2)(item, target)

    assert not (result / "Extensions").exists(), "LunaStore only signs extensions found in PlugIns"
    for extension in (result / "PlugIns").glob("*.appex"):
        details = read(extension / "Info.plist")
        assert details["CFBundleIdentifier"].startswith(info["CFBundleIdentifier"] + "."), details["CFBundleIdentifier"]
        for key in ("CFBundleShortVersionString", "CFBundleVersion"):
            details[key] = info[key]
        write(extension / "Info.plist", details)


if __name__ == "__main__":
    {"prepare": prepare, "merge": merge}[sys.argv[1]](*map(Path, sys.argv[2:]))
