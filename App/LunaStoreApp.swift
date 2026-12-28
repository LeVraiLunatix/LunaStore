import SwiftUI
import SwiftData

@main @MainActor
struct LunaStoreApp: App {
    private let store: Store?
    private let failure: String?
    @AppStorage("appearance") private var appearance = "system"
    @Environment(\.scenePhase) private var phase

    init() {
        do {
            store = try Store()
            failure = nil
        } catch {
            store = nil
            failure = error.localizedDescription
        }
    }

    var body: some Scene {
        WindowGroup {
            if let store {
                Home()
                    .environment(store)
                    .modelContainer(store.container)
                    .preferredColorScheme(appearance == "system" ? nil : appearance == "dark" ? .dark : .light)
                    .tint(.lunar)
                    .onChange(of: phase) { _, value in
                        if value == .active {
                            if UserDefaults.standard.bool(forKey: "onboarded") {
                                Task { await store.maintain(background: false) }
                            }
                        }
                        if value == .background { store.schedule() }
                    }
                    .onOpenURL { url in
                        guard url.isFileURL, url.pathExtension.lowercased() == "ipa" else { return }
                        Task { await store.open(url) }
                    }
            } else {
                ContentUnavailableView("Storage unavailable", systemImage: "externaldrive.badge.exclamationmark",
                                       description: Text(failure ?? "SwiftData"))
            }
        }
        .backgroundTask(.appRefresh(Scheduler.id)) { [store] in
            await store?.background()
        }
    }
}

struct Home: View {
    @Environment(Store.self) private var store
    @AppStorage("onboarded") private var onboarded = false

    var body: some View {
        @Bindable var model = store
        TabView(selection: $model.selected) {
            Tab("Home", systemImage: "moon.stars.fill", value: 0) { DiscoverView() }
            Tab("My Apps", systemImage: "square.grid.2x2.fill", value: 1) { MyAppsView() }
                .badge(store.updates.count)
            Tab("Sources", systemImage: "square.stack.3d.up.fill", value: 2) { SourcesView() }
            Tab("Settings", systemImage: "gearshape.fill", value: 3) { SettingsView() }
        }
        .sensoryFeedback(.selection, trigger: store.selected)
        #if targetEnvironment(simulator)
        .sheet(isPresented: .constant(["help", "advanced", "history", "detail"].contains(Demo.screen))) {
            NavigationStack { Demo() }
        }
        #endif
        .sheet(item: $model.review) { item in
            ReviewView(approval: item).interactiveDismissDisabled()
        }
        .sheet(isPresented: $model.showPhoneSetup) {
            NavigationStack {
                PhoneSetup().toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { store.showPhoneSetup = false }.disabled(store.signer.working)
                    }
                }
            }
        }
        .fullScreenCover(isPresented: Binding(get: { !onboarded }, set: { onboarded = !$0 })) {
            OnboardingView().interactiveDismissDisabled().storeErrors()
        }
        .storeErrors(enabled: onboarded)
        .task(id: onboarded) {
            guard onboarded else { return }
            await store.signer.resume()
            for event in store.events where event.pending != nil {
                await store.recover(event, silent: true)
            }
            await store.remindOwn()
            await store.maintain(background: false)
            #if targetEnvironment(simulator)
            if let tab = ProcessInfo.processInfo.environment["LUNA_TAB"], tab == String(store.selected) {
                let ready = URL.temporaryDirectory.appending(path: "tab-\(store.selected).ready")
                let timestamps = store.sources.map { String(Int($0.lastSyncUnixSeconds)) }
                let state = ([String(store.listings.count)] + timestamps).joined(separator: " ")
                try? state.write(to: ready, atomically: true, encoding: .utf8)
            }
            #endif
        }
    }
}

#if targetEnvironment(simulator)
private struct Demo: View {
    static let screen = ProcessInfo.processInfo.environment["LUNA_TAB"] ?? ""
    @Environment(Store.self) private var store
    var body: some View {
        switch Demo.screen {
        case "help": HelpView()
        case "advanced": AdvancedView()
        case "history": ActivityView()
        default: if let item = store.listings.first { ListingDetail(item: item) }
        }
    }
}
#endif
