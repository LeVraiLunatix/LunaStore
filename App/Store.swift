import SwiftData
import SwiftUI
import OSLog
import UserNotifications

@Observable @MainActor
final class Store {
    let container: ModelContainer
    var context: ModelContext { container.mainContext }
    var sources: [Repository] = []
    var apps: [Tracked] = []
    var events: [Event] = []
    var active: Event?
    var stage = ""
    var fraction: Double?
    var error: String?
    var selected = 0
    var showSettings = false
    var showContainer = false
    var syncing = Set<String>()
    var paired: Status?
    var checking = false
    var review: Approval?
    var showPhoneSetup = false
    var waiting = [String]()
    var draining = false
    var retry = false
    var own: Listing?
    var attempted = Set<String>()
    let ownExpiry = LocalPlan.profile()?["ExpirationDate"] as? Date
    let vpn = LocalDevVPNManager()
    let signer = DeviceSigner()
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "LunaStore", category: "Store")
    var busy: Bool { active != nil || draining }
    var listings: [Listing] { sources.flatMap { $0.feed?.apps ?? [] }.filter { $0.bundle != Store.ownBundle } }

    init() throws {
        UserDefaults.standard.register(defaults: ["autoUpdate": true, "autoRefresh": true])
        container = try ModelContainer(for: Repository.self, Tracked.self, Event.self)
        #if targetEnvironment(simulator)
        if let screen = ProcessInfo.processInfo.environment["LUNA_TAB"] {
            UserDefaults.standard.set(screen != "welcome", forKey: "onboarded")
            if let tab = Int(screen), (0...5).contains(tab) { selected = tab }
            showSettings = screen == "settings"
            showPhoneSetup = screen == "setup"
            if screen == "add" { selected = 2 }
        }
        #endif
        sources = try context.fetch(FetchDescriptor<Repository>(sortBy: [SortDescriptor(\.origin)]))
        apps = try context.fetch(FetchDescriptor<Tracked>(sortBy: [SortDescriptor(\.expiry)]))
        events = try context.fetch(FetchDescriptor<Event>(sortBy: [SortDescriptor(\.started, order: .reverse)]))
        for event in events where event.outcome == "running" {
            let replaced = event.label == "LunaStore"
                && UserDefaults.standard.string(forKey: "selfTarget") == Store.version + "/" + Store.build
            event.outcome = replaced ? "done" : "interrupted"
        }
        let unseeded = Catalog.unseeded(UserDefaults.standard.stringArray(forKey: "seededSources"),
                                        seededBefore: UserDefaults.standard.bool(forKey: "seeded"))
        for origin in unseeded where !sources.contains(where: { $0.origin == origin }) {
            let item = Repository(origin)
            context.insert(item)
            sources.append(item)
        }
        try context.save()
        UserDefaults.standard.set(Catalog.defaults, forKey: "seededSources")
    }

    /// Shown even without a certificate: the screens say so themselves, and hold the user's apps.
    func openContainer() async {
        selected = 1
        do { try await signer.shareWithContainer() } catch { report(error) }
        showContainer = true
    }

    func report(_ failure: Error) {
        error = Self.message(failure)
        logger.error("Operation failed: \(String(describing: failure), privacy: .private)")
    }

    static func message(_ failure: Error) -> String {
        if let known = failure as? StoreError { return known.localizedDescription }
        let ns = failure as NSError
        return "\(ns.domain) · \(ns.code) · \(ns.localizedDescription)"
    }

    func save() {
        do { try context.save() } catch { report(error) }
    }

    func add(_ input: String) async {
        do {
            let origin = try Catalog.secure(input.trimmingCharacters(in: .whitespacesAndNewlines)).absoluteString
            try check(!sources.contains { $0.origin == origin }, String(localized: "Source already added"))
            let item = Repository(origin)
            context.insert(item)
            sources.append(item)
            save()
            await sync(item)
        } catch { report(error) }
    }

    func sync(_ one: Repository? = nil, staleOnly: Bool = false) async {
        for source in one.map({ [$0] }) ?? sources {
            let origin = source.origin
            // 5 minutes, what GitHub caches: a release just published must show on the next opening.
            if staleOnly, let date = source.lastSync, (-300.0...0.0).contains(date.timeIntervalSinceNow) { continue }
            guard syncing.insert(origin).inserted else { continue }
            defer { syncing.remove(origin) }
            do {
                let feed = try await PublicNetwork.catalog(origin)
                source.payload = try JSONEncoder().encode(feed)
                source.cached = feed
                source.lastSyncUnixSeconds = Date().timeIntervalSince1970
                source.issue = nil
            } catch {
                source.issue = Self.message(error)
            }
            save()
        }
    }

    func remove(_ source: Repository) {
        guard !syncing.contains(source.origin) else { return }
        sources.removeAll { $0 === source }
        context.delete(source)
        save()
    }

    func listing(_ app: Tracked) -> Listing? {
        guard let origin = app.record?.origin else { return nil }
        return listings.first { $0.bundle == app.bundle && $0.origin == origin }
    }

    func update(_ app: Tracked) -> Listing? {
        guard let record = app.record, let item = listing(app),
              item.latest.newer(than: record.version, build: record.build) else { return nil }
        return item
    }

    func pair(_ code: String = "") async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do {
            let pairing = try code.isEmpty ? Keychain.load() : Pairing(code)
            let status: Status = try await Bridge(pair: pairing).call("status")
            if !code.isEmpty { try Keychain.save(code) }
            paired = status
        } catch {
            paired = nil
            report(error)
        }
    }

    /// Removes the app and its data from the iPhone, which frees its place at once.
    func delete(_ app: Tracked) async {
        guard !busy else { return }
        do {
            try await signer.loadApps()
            for found in signer.phoneApps ?? [] where found.bundle == app.bundle || found.bundle.hasSuffix("." + app.bundle) {
                try await signer.uninstall(found.bundle)
            }
            forget(app)
        } catch { report(error) }
    }

    /// Same, from the list of what is on the iPhone.
    func delete(_ app: PhoneApp) async {
        guard !busy else { return }
        do {
            try await signer.uninstall(app.bundle)
            for tracked in apps where app.bundle == tracked.bundle || app.bundle.hasSuffix("." + tracked.bundle) {
                forget(tracked)
            }
        } catch { report(error) }
    }

    func forget(_ app: Tracked) {
        guard !busy else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [app.bundle])
        apps.removeAll { $0 === app }
        context.delete(app)
        save()
        schedule()
    }

    func prune() async {
        guard !busy else { return }
        let keep = Set(apps.map(\.fileName) + events.compactMap { $0.review?.fileName })
        do { try await ArchiveVault.shared.prune(keeping: keep) } catch { report(error) }
    }

    func notifications(_ enable: Bool) async {
        do {
            if enable { try await Reminders.authorize() }
            UserDefaults.standard.set(enable, forKey: "alerts")
            if !enable { UNUserNotificationCenter.current().removeAllPendingNotificationRequests() }
            else {
                for app in managed {
                    try await Reminders.set(id: app.bundle, name: app.record?.name ?? app.bundle, expiry: app.expiry)
                }
                await remindOwn()
            }
        } catch { report(error) }
    }

    /// If LunaStore's own signature runs out, nothing else can renew: warn about it too.
    func remindOwn() async {
        guard let ownExpiry else { return }
        do { try await Reminders.set(id: Store.ownBundle, name: "LunaStore", expiry: ownExpiry) }
        catch { report(error) }
    }

    func schedule() {
        let dates = managed.map(\.expiry) + [ownExpiry].compactMap { $0 }
        do { try Scheduler.update(dates, retry: retry || events.contains { $0.pending != nil }) }
        catch { report(error) }
    }

    func export() throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "LunaStore-\(UUID().uuidString).txt")
        let lines = events.map {
            "\($0.started.ISO8601Format()) \($0.action) \($0.stages.joined(separator: " → ")) \($0.outcome)"
        }
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
