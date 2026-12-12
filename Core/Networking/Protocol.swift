import Foundation

struct Pairing: Sendable {
    let base: URL
    let pin, token: String
    init(_ raw: String) throws {
        let fields = raw.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "|")
        guard fields.count == 3, fields[1].validDigest, fields[2].validDigest,
              let url = try? Catalog.secure(fields[0]), let host = url.host, host.hasSuffix(".local"),
              url.path.isEmpty, url.query == nil, let port = url.port, (1...65535).contains(port)
        else { throw StoreError.invalid("Pairing code") }
        base = url
        pin = fields[1]
        token = fields[2]
    }
}

struct Status: Decodable, Sendable {
    let team, device, namespace: String
    let certificates: [String]
}

struct Component: Codable, Sendable {
    let original, target: String
    let privacy, entitlements, configured: [String]
}

struct Profile: Codable, Sendable {
    let id, uuid, certificate: String
    let expiry: Double
}

struct Receipt: Codable, Sendable {
    let team: String
    let profiles: [Profile]
}

struct Job: Codable, Sendable {
    let id, stage, digest, binding, team, device: String
    let parts: [Component]
    let receipt: Receipt?
    let error: String?

    func validate(bundle: String, hash: String) throws {
        try check(stage == "review" && id.count == 32 && id.allSatisfy(\.isHexDigit)
                  && digest == hash && binding.validDigest && parts.first?.original == bundle,
                  "Review mismatch")
    }

    func confirmed(for review: Job) throws -> Receipt {
        guard stage == "done", id == review.id, digest == review.digest, binding == review.binding,
              let receipt, receipt.team == review.team, !receipt.profiles.isEmpty,
              receipt.profiles.map(\.id) == review.parts.map(\.target),
              receipt.profiles.allSatisfy({ $0.expiry > Date.now.timeIntervalSince1970 })
        else { throw StoreError.invalid(error ?? "Installation unconfirmed") }
        return receipt
    }
}

enum RefreshPolicy {
    static func due(_ expiry: Date, now: Date = .now) -> Bool {
        expiry.timeIntervalSince(now) <= 48 * 3600
    }

    static func next(_ dates: [Date], retry: Bool, now: Date = .now) -> Date {
        if retry { return now.addingTimeInterval(3600) }
        return max(now.addingTimeInterval(1800),
                   min(now.addingTimeInterval(12 * 3600),
                       dates.min()?.addingTimeInterval(-48 * 3600) ?? .distantFuture))
    }
}
