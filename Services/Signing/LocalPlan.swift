import Foundation
import CryptoKit
import ZIPFoundation

struct LocalPlan: Sendable {
    let root, app: URL
    let job: Job
    let device: String
    func clear() { try? FileManager.default.removeItem(at: root) }

    /// The provisioning profile LunaStore was installed with.
    static func profile() -> [String: Any]? {
        guard let file = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let bytes = try? Data(contentsOf: file), bytes.count < 4_194_304,
              let start = bytes.range(of: Data("<?xml".utf8)), let end = bytes.range(of: Data("</plist>".utf8)),
              end.upperBound > start.lowerBound else { return nil }
        return try? PropertyListSerialization.propertyList(from: bytes[start.lowerBound..<end.upperBound], format: nil)
            as? [String: Any]
    }
}

extension ArchiveVault {
    func plan(_ candidate: Candidate, team: String, device: String) throws -> LocalPlan {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        var keep = false
        defer { if !keep { try? fm.removeItem(at: root) } }
        let archive = try Archive(url: candidate.file, accessMode: .read)
        // PackageAudit has already checked the complete archive. Bound actual extracted bytes too.
        var total = 0
        for entry in archive where entry.path.hasPrefix("Payload/") && entry.type != .directory {
            try Task.checkCancellation()
            let components = entry.path.components(separatedBy: "/")
            try check(entry.type == .file && !entry.path.contains("\\") && !entry.path.contains(":")
                      && !entry.path.utf8.contains(0) && !components.contains(where: { ["",".",".."].contains($0) }),
                      "Unsafe ZIP path")
            // Those components cannot leave root. Do not compare standardized paths: on iPhone, "/private"
            // is dropped from a folder that exists and kept on a file not yet written.
            let destination = root.appendingPathComponent(entry.path)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: destination, options: .withoutOverwriting)
            let file = try FileHandle(forWritingTo: destination)
            defer { try? file.close() }
            var count = 0
            let crc = try archive.extract(entry) { chunk in
                try Task.checkCancellation()
                total += chunk.count
                count += chunk.count
                try check(total <= 3_221_225_472 && UInt64(count) <= entry.uncompressedSize, "ZIP size")
                try file.write(contentsOf: chunk)
            }
            try check(UInt64(count) == entry.uncompressedSize && crc == entry.checksum, "CRC32")
        }
        let payload = root.appending(path: "Payload", directoryHint: .isDirectory)
        let roots = try fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil).filter { $0.pathExtension == "app" }
        guard roots.count == 1, let app = roots.first else { throw StoreError.invalid("Payload") }
        let original = candidate.audit.bundle
        let prefix = "ls." + team.lowercased() + "."
        let identifier = Bundle.main.bundleIdentifier
        let current = identifier?.lowercased()
        let own = "app.lunastore.lunastore"
        var renewalID: String?
        if original.lowercased() == own || current == prefix + original.lowercased() {
            // Only the copy this install came from, or a newer one from LunaStore's own releases
            // whose published checksum matches.
            let official = candidate.listing?.origin == Catalog.own
            let source = official ? candidate.file : Bundle.main.url(forResource: "LunaSeed", withExtension: "ipa")
            let expected = official ? candidate.listing?.latest.hash
                : source.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }.map { SHA256.hash(data: $0).hex }
            guard original == own, candidate.listing == nil || official,
                  let identifier, identifier.lowercased().contains("lunastore"),
                  let ids = LocalPlan.profile()?["TeamIdentifier"] as? [String], ids.contains(team),
                  let source, expected == candidate.digest else {
                throw StoreError.invalid(String(localized: "Renew with the original IPA and the team that installed LunaStore."))
            }
            renewalID = identifier
            try fm.copyItem(at: source, to: app.appending(path: "LunaSeed.ipa"))
        }

        var parts = [Component]()
        func inspect(_ folder: URL, framework: Bool) throws {
            let path = folder.appending(path: "Info.plist")
            let size = try path.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            try check((1...1_048_576).contains(size), "Info.plist")
            guard var info = try PropertyListSerialization.propertyList(from: Data(contentsOf: path), format: nil) as? [String: Any]
            else { throw StoreError.invalid("Info.plist") }
            let name = try Catalog.field(info, "CFBundleExecutable")
            try check(!name.contains("/") && !name.contains("\\") && !name.utf8.contains(0)
                      && name != "." && name != ".." && !fm.fileExists(atPath: folder.appending(path: "SC_Info").path),
                      "Invalid executable")
            let binary = folder.appending(path: name)
            let attrs = try binary.resourceValues(forKeys: [.isRegularFileKey])
            try check(attrs.isRegularFile == true, "Missing executable")
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
            if !framework {
                let bid = try Catalog.field(info, "CFBundleIdentifier")
                // LunaStore renews under the identifier it has, and its extensions follow it.
                let target = renewalID.map { $0 + bid.dropFirst(original.count) } ?? (prefix + bid)
                try check(target.count <= 255 && bid.range(of: #"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil
                          && (parts.isEmpty ? bid == original : bid.hasPrefix(original + "."))
                          && !parts.contains { $0.target.lowercased() == target.lowercased() }
                          && parts.count < 12, "Invalid App ID")
                if !parts.isEmpty { try check(target.lowercased() != current, "Reserved App ID") }
                parts.append(Component(original: bid, target: target,
                    privacy: info.keys.filter { $0.contains("UsageDescription") }.sorted(), entitlements: [], configured: []))
                info["CFBundleIdentifier"] = target
                let key = "BGTaskSchedulerPermittedIdentifiers"
                if let tasks = info[key] as? [String] {
                    info[key] = tasks.map { $0.hasPrefix(bid + ".") ? target + String($0.dropFirst(bid.count)) : $0 }
                }
                let bytes = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
                try bytes.write(to: path, options: .atomic)
            }
            for dir in ["PlugIns","Frameworks"] {
                let base = folder.appending(path: dir, directoryHint: .isDirectory)
                if !fm.fileExists(atPath: base.path) { continue }
                let nested = try fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
                for child in nested where fm.fileExists(atPath: child.appending(path: "Info.plist").path) {
                    let isFramework = dir == "Frameworks"
                    try check(isFramework ? child.pathExtension == "framework" : folder == app && child.pathExtension == "appex",
                              "Unsupported nested bundle")
                    try inspect(child, framework: isFramework)
                }
            }
        }
        try inspect(app, framework: false)
        let binding = SHA256.hash(data: Data((["device-v1", candidate.digest, team, device] + parts.map(\.target))
            .joined(separator: "|").utf8)).hex
        let job = Job(id: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
                      stage: "review", digest: candidate.digest, binding: binding, team: team, device: String(device.suffix(6)),
                      parts: parts, receipt: nil, error: nil)
        keep = true
        return LocalPlan(root: root, app: app, job: job, device: device)
    }
}
