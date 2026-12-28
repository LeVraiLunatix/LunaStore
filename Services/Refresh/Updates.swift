import Foundation

extension Store {
    static let ownBundle = "app.lunastore.lunastore"
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }

    /// The copy this install came from, used to renew LunaStore itself.
    var seed: URL? { Bundle.main.url(forResource: "LunaSeed", withExtension: "ipa") }
    var managed: [Tracked] { apps.filter { $0.bundle != Store.ownBundle } }
    var updates: [Listing] { managed.compactMap { update($0) } }
    var ownUpdate: Listing? {
        own.flatMap { $0.latest.newer(than: Store.version, build: Store.build) ? $0 : nil }
    }

    func checkOwn() async {
        guard let feed = try? await PublicNetwork.catalog(Catalog.own) else { return }
        own = feed.apps.first { $0.bundle == Store.ownBundle }
    }

    /// Reloads stale sources, then installs new versions if the iPhone is able to.
    /// LunaStore itself is only replaced in the background: installing it closes the app.
    func maintain(background: Bool) async {
        // Pairing is checked again here: LocalDevVPN may have been turned on since launch.
        if signer.enabled && !signer.working && signer.hasKeys && signer.device.isEmpty && !signer.teams.isEmpty {
            try? await signer.verify()
        }
        await sync(staleOnly: true)
        await checkOwn()
        guard UserDefaults.standard.bool(forKey: "autoUpdate"), !busy else { return }
        let pending = updates + (background ? [ownUpdate].compactMap { $0 } : [])
        guard !pending.isEmpty else { return }
        var able = true
        if signer.enabled {
            if signer.ready { able = await vpn.reachable() } else { able = false }
        }
        if able {
            for item in pending {
                guard !Task.isCancelled else { break }
                // One try per version and per launch, so a failing app is not downloaded over and over.
                guard attempted.insert(item.id + item.latest.version + (item.latest.build ?? "")).inserted else { continue }
                await prepare(item, quiet: true, automatic: true)
            }
        }
        let left = updates.map(\.name) + [ownUpdate?.name].compactMap { $0 }
        if background && !left.isEmpty {
            await Reminders.notify(String(localized: "Updates available"), left.joined(separator: ", "))
        }
    }

    /// An IPA sent to LunaStore from Files or a share sheet.
    func open(_ url: URL) async {
        await signer.resume()
        // An update already running must not make the file disappear.
        while signer.working || busy { try? await Task.sleep(for: .milliseconds(200)) }
        await prepare(input: url)
        // iOS leaves a copy behind; it is no longer needed once LunaStore has its own.
        if review != nil && url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
    }

    func updateAll() async {
        for item in updates { await prepare(item, quiet: true) }
    }
}
