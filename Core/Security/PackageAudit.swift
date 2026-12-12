import Foundation
import ZIPFoundation

struct PackageAudit: Sendable {
    let bundle, name, version, build: String
    let minimum: String?
    let privacy: [String]

    static func read(_ file: URL) throws -> Self {
        let zip = try Archive(url: file, accessMode: .read)
        var used = Set<String>()
        var total: UInt64 = 0
        var root: [String: Any]?
        var privacy = Set<String>()
        for entry in zip {
            try Task.checkCancellation()
            var path = entry.path
            if entry.type == .directory && path.hasSuffix("/") { path.removeLast() }
            let parts = path.components(separatedBy: "/")
            try check(entry.type != .symlink && !path.contains("\\") && !path.contains(":")
                      && !parts.contains(where: { ["", ".", ".."].contains($0) })
                      && parts.count < 80 && used.count < 50_000 && used.insert(path.lowercased()).inserted,
                      "Unsafe ZIP path")
            try check(entry.uncompressedSize <= 3_221_225_472 - total, "ZIP size")
            total += entry.uncompressedSize
            guard parts.count >= 3, parts[0] == "Payload", parts.last == "Info.plist",
                  parts[1].hasSuffix(".app"), parts.count == 3 || parts[parts.count - 2].hasSuffix(".appex")
            else { continue }
            try check(entry.uncompressedSize <= 1_048_576, "Info.plist size")
            var data = Data()
            let crc = try zip.extract(entry) { chunk in
                try check(data.count + chunk.count <= 1_048_576, "ZIP size")
                data.append(chunk)
            }
            try check(crc == entry.checksum, "CRC32")
            guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { throw StoreError.invalid("Info.plist") }
            if parts.count == 3 {
                try check(root == nil, "Multiple apps")
                root = info
            }
            for (key, value) in info where key.contains("UsageDescription") {
                privacy.insert("\(key) · \(String(describing: value).prefix(512))")
            }
        }
        guard let info = root else { throw StoreError.invalid("Payload/*.app/Info.plist") }
        let id = try Catalog.field(info, "CFBundleIdentifier")
        return Self(bundle: id, name: (info["CFBundleDisplayName"] ?? info["CFBundleName"]) as? String ?? id,
                    version: try Catalog.field(info, "CFBundleShortVersionString"),
                    build: try Catalog.field(info, "CFBundleVersion"),
                    minimum: info["MinimumOSVersion"] as? String, privacy: privacy.sorted())
    }
}
