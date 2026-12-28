import Foundation
import SwiftData

@Model
final class Repository: Identifiable {
    @Attribute(.unique) var origin: String
    var payload: Data?
    var issue: String?
    // Keep the persistent key distinct from Core Data's "isUpdated" state.
    var lastSyncUnixSeconds: Double = 0
    var lastSync: Date? {
        guard lastSyncUnixSeconds > 0 else { return nil }
        return Date(timeIntervalSince1970: lastSyncUnixSeconds)
    }
    @Transient var cached: Feed? = nil
    var feed: Feed? {
        if let cached { return cached }
        guard let payload else { return nil }
        cached = try? JSONDecoder().decode(Feed.self, from: payload)
        return cached
    }
    init(_ url: String) { origin = url }
}

@Model
final class Tracked: Identifiable {
    @Attribute(.unique) var bundle: String
    var installed: Date
    var refreshed: Date
    var expiry: Date
    var fileName: String
    var details: Data
    var record: Managed? { try? JSONDecoder().decode(Managed.self, from: details) }
    var file: URL { URL.applicationSupportDirectory.appending(path: "Archives").appending(path: fileName) }

    init(_ bundle: String) {
        self.bundle = bundle
        installed = .now
        refreshed = .now
        expiry = .distantPast
        fileName = ""
        details = Data()
    }
}

struct Managed: Codable, Sendable {
    let name, version, build, digest, binding: String
    let origin: String?
    let icon: URL?
    let receipt: Receipt
}

struct Pending: Codable, Sendable {
    let job: Job
    let name, bundle, version, build, fileName: String
    let origin: String?
    let icon: URL?
}

@Model
final class Event: Identifiable {
    var started: Date
    var label: String
    var action: String
    var stages: [String]
    var outcome: String
    var issue: String?
    var pending: Data?
    var review: Pending? { pending.flatMap { try? JSONDecoder().decode(Pending.self, from: $0) } }

    init(_ action: String, _ label: String) {
        self.action = action
        self.label = label
        started = .now
        stages = []
        outcome = "running"
    }
}
