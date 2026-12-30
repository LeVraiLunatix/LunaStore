import Foundation

enum StoreError: Error, LocalizedError, Sendable {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let message): message }
    }
}

func check(_ value: Bool, _ reason: String) throws {
    if !value { throw StoreError.invalid(reason) }
}

enum Catalog {
    /// LunaStore's own releases: the only source allowed to replace LunaStore.
    static let own = "https://github.com/LeVraiLunatix/lunastore-releases/releases/latest/download/source.json"
    static let defaults = [
        "https://github.com/trysona/sona/releases/latest/download/source.json",
        "https://raw.githubusercontent.com/LeVraiLunatix/drivecord-releases/main/source.json",
        "https://raw.githubusercontent.com/LeVraiLunatix/somna/HEAD/altstore/apps.json",
        // A third party's build of Manic EMU: the project itself publishes no source.
        "https://github.com/vancez/ManicEMU/releases/latest/download/altstore.json",
        "https://apps.altstore.io/",
        "https://alt.getutm.app",
        "https://xitrix.github.io/iTorrent/AltStore.json",
        "https://raw.githubusercontent.com/Aidoku/Aidoku/altstore/apps.json"
    ]

    /// Screenshots for a source that gives none, by source so that no other one can borrow them.
    static let pictures: [String: [URL]] = {
        let folder = "https://raw.githubusercontent.com/LeVraiLunatix/LunaStore/main/Docs/screenshots/"
        func urls(_ names: [String]) -> [URL] { names.compactMap { URL(string: folder + $0) } }
        return [own: urls(["accueil.png", "fiche.png", "sources.png", "reglages.png"]),
                defaults[0]: urls(["accueil", "nouveautes", "mix", "selection", "annee"].map { "sona/" + $0 + ".jpg" })]
    }()

    /// Built-in sources never added on this iPhone. Each is added once, so removing one is kept.
    static func unseeded(_ added: [String]?, seededBefore: Bool) -> [String] {
        // Installs made before this list existed got the first two, Sona and Drivecord.
        let done = added ?? (seededBefore ? Array(defaults.prefix(2)) : [])
        return defaults.filter { !done.contains($0) }
    }

    static func secure(_ text: String) throws -> URL {
        guard let u = URL(string: text), u.scheme?.lowercased() == "https",
              u.user == nil, u.password == nil, let host = u.host, !host.isEmpty,
              u.fragment == nil, text.count < 4096 else { throw StoreError.invalid("HTTPS URL") }
        return u
    }

    typealias Object = [String: Any]
    static func field(_ object: Object, _ key: String) throws -> String {
        guard let value = object[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw StoreError.invalid(key) }
        return value
    }

    static func parse(_ bytes: Data, origin: String) throws -> Feed {
        _ = try secure(origin)
        guard bytes.count <= 8_388_608,
              let json = try JSONSerialization.jsonObject(with: bytes) as? Object,
              let items = json["apps"] as? [Object], items.count <= 5000
        else { throw StoreError.invalid("JSON / apps") }
        let name = try field(json, "name")
        var identifiers = Set<String>()
        let apps = try items.map { item -> Listing in
            let bundle = try field(item, "bundleIdentifier")
            try check(bundle.range(of: #"^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$"#, options: .regularExpression) != nil
                      && identifiers.insert(bundle.lowercased()).inserted, "bundleIdentifier")
            let list = item["versions"] == nil ? [item] : (item["versions"] as? [Object] ?? [])
            try check(!list.isEmpty && list.count <= 2000, "versions")
            let versions = try list.map { v -> Release in
                let hash = (v["sha256"] as? String)?.lowercased()
                try check(v["sha256"] == nil || hash?.validDigest == true, "SHA-256")
                let size = (v["size"] as? NSNumber)?.int64Value
                try check((size ?? 0) >= 0, "size")
                return Release(version: try field(v, "version"), build: v["buildVersion"] as? String,
                               date: (v["date"] ?? v["versionDate"]) as? String ?? "",
                               notes: (v["localizedDescription"] ?? v["versionDescription"]) as? String,
                               download: try secure(field(v, "downloadURL")), size: size, hash: hash,
                               minimum: v["minOSVersion"] as? String, maximum: v["maxOSVersion"] as? String)
            }
            func strings(_ value: Any?) -> [String] {
                if let dict = value as? Object { return dict.keys.sorted() }
                return (value as? [Any] ?? []).compactMap { entry in
                    if let dict = entry as? Object { return (dict["name"] ?? dict["identifier"]) as? String }
                    return entry as? String
                }
            }
            let permissions = item["appPermissions"] as? Object
            let shots = item["screenshots"] ?? item["screenshotURLs"]
            let images = (shots as? Object)?["iphone"] ?? shots
            let urls = (images as? [Any] ?? []).compactMap { element -> URL? in
                let raw = (element as? Object)?["imageURL"] ?? element
                return (raw as? String).flatMap { try? secure($0) }
            }
            return Listing(origin: origin, source: name, bundle: bundle, name: try field(item, "name"),
                           developer: try field(item, "developerName"), category: item["category"] as? String,
                           summary: item["localizedDescription"] as? String ?? "",
                           icon: try (item["iconURL"] as? String).map(secure), screenshots: urls.isEmpty ? pictures[origin] ?? [] : urls,
                           permissions: strings(permissions?["privacy"]) + strings(item["permissions"]),
                           entitlements: strings(permissions?["entitlements"]), versions: versions,
                           subtitle: item["subtitle"] as? String, tint: item["tintColor"] as? String)
        }
        return Feed(name: name, summary: (json["description"] ?? json["subtitle"]) as? String,
                    icon: try (json["iconURL"] as? String).map(secure), apps: apps,
                    featured: json["featuredApps"] as? [String] ?? [])
    }
}

struct Feed: Codable, Sendable {
    let name: String
    let summary: String?
    let icon: URL?
    let apps: [Listing]
    let featured: [String]
}

struct Listing: Codable, Identifiable, Sendable {
    var id: String { origin + "#" + bundle }
    let origin, source, bundle, name, developer: String
    let category: String?
    let summary: String
    let icon: URL?
    let screenshots: [URL]
    let permissions, entitlements: [String]
    let versions: [Release]
    var subtitle: String?
    var tint: String?
    var latest: Release { versions[0] }
}

struct Release: Codable, Sendable {
    let version: String
    let build: String?
    let date: String
    let notes: String?
    let download: URL
    let size: Int64?
    let hash, minimum, maximum: String?

    func newer(than version: String, build: String) -> Bool {
        let order = self.version.compare(version, options: .numeric)
        return order == .orderedDescending ||
          (order == .orderedSame && (self.build ?? "").compare(build, options: .numeric) == .orderedDescending)
    }
}

extension String {
    var validDigest: Bool {
        utf8.count == 64 && utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
