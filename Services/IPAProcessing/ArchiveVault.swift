import Foundation
import CryptoKit

struct Candidate: Sendable {
    let file: URL
    let audit: PackageAudit
    let digest: String
    let listing: Listing?
}

actor ArchiveVault {
    static let shared = ArchiveVault()
    private let folder = URL.applicationSupportDirectory.appending(path: "Archives", directoryHint: .isDirectory)

    func stage(_ input: URL, listing: Listing?, expected: String? = nil, cached: Bool = false) throws -> Candidate {
        let scoped = input.startAccessingSecurityScopedResource()
        defer { if scoped { input.stopAccessingSecurityScopedResource() } }
        let info = try input.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        try check(info.isRegularFile == true && (1...1_073_741_824).contains(info.fileSize ?? 0), "IPA size")
        if let size = listing?.latest.size, size > 0 {
            try check(Int64(info.fileSize ?? -1) == size, "IPA size mismatch")
        }
        let fm = FileManager.default
        var directory = folder
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
        let copy = cached ? input : folder.appending(path: UUID().uuidString + ".ipa")
        if !cached { try fm.copyItem(at: input, to: copy) }
        do {
            var sha = SHA256()
            let file = try FileHandle(forReadingFrom: copy)
            defer { try? file.close() }
            while let block = try file.read(upToCount: 256 * 1024), !block.isEmpty {
                try Task.checkCancellation()
                sha.update(data: block)
            }
            let digest = sha.finalize().hex
            if let expected = expected ?? listing?.latest.hash { try check(digest == expected, "SHA-256 mismatch") }
            let audit = try PackageAudit.read(copy)
            if let listing {
                try check(audit.bundle == listing.bundle && audit.version == listing.latest.version &&
                          (listing.latest.build == nil || listing.latest.build == audit.build), "IPA metadata mismatch")
            }
            let os = ProcessInfo.processInfo.operatingSystemVersion
            let current = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            for minimum in [audit.minimum, listing?.latest.minimum].compactMap({ $0 }) {
                try check(current.compare(minimum, options: .numeric) != .orderedAscending, "iOS ≥ \(minimum)")
            }
            if let limit = listing?.latest.maximum {
                try check(current.compare(limit, options: .numeric) != .orderedDescending, "iOS ≤ \(limit)")
            }
            return Candidate(file: copy, audit: audit, digest: digest, listing: listing)
        } catch {
            if !cached { try? fm.removeItem(at: copy) }
            throw error
        }
    }

    func prune(keeping names: Set<String>) throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where file.pathExtension == "ipa" && !names.contains(file.lastPathComponent) {
            try FileManager.default.removeItem(at: file)
        }
    }
}

extension Sequence where Element == UInt8 {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
