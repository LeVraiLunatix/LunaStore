import Foundation
import Security
import Observation
import CryptoKit

#if LUNA_MOBILE
@_silgen_name("luna_request")
private func lunaRequest(_ text: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
@_silgen_name("luna_release")
private func lunaRelease(_ result: UnsafeMutablePointer<CChar>)
#endif

private enum NativeEngine {
    static func send(_ input: Data) async throws -> Data {
        try await Task.detached(priority: .userInitiated) { () throws -> Data in
            #if LUNA_MOBILE
            let string = String(decoding: input, as: UTF8.self)
            guard let pointer = string.withCString({ lunaRequest($0) }) else { throw StoreError.invalid("Engine") }
            defer { lunaRelease(pointer) }
            return Data(bytes: pointer, count: strlen(pointer))
            #else
            throw StoreError.invalid(String(localized: "Install the ARM64 build from Actions."))
            #endif
        }.value
    }
}

private enum DeviceKeys {
    /// RemotePairing, for the way through LocalDevVPN.
    static let remote = "local-remote-pairing"
    /// The classic pairing record, for the direct way.
    static let classic = "local-lockdown-pairing"

    static func query(_ account: String) -> [String: Any] {
        var q = Keychain.query()
        q[kSecAttrAccount as String] = account
        return q
    }

    static func load(_ account: String = remote) throws -> Data {
        var q = query(account)
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let bytes = item as? Data else {
            throw StoreError.invalid(String(localized: "Import the pairing file first."))
        }
        return bytes
    }

    static func store(_ data: Data, _ account: String = remote) throws {
        let q = query(account)
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(q as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(q.merging(attributes) { $1 } as CFDictionary, nil)
        }
        try check(status == errSecSuccess, "Keychain \(status)")
    }

    static func clear() throws {
        for account in [remote, classic] {
            let status = SecItemDelete(query(account) as CFDictionary)
            try check(status == errSecSuccess || status == errSecItemNotFound, "Keychain \(status)")
        }
    }
}

/// This iPhone's own addresses on Wi-Fi or Personal Hotspot: cellular and VPN links are point to point.
private func localAddresses() -> [String] {
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0 else { return [] }
    defer { freeifaddrs(first) }
    var found = [String]()
    var next = first
    while let item = next?.pointee {
        next = item.ifa_next
        let flags = Int32(item.ifa_flags)
        guard flags & IFF_UP != 0, flags & (IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
              let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
        var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 {
            found.append(String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
    }
    return found
}

struct SigningTeam: Decodable, Identifiable {
    let team: String
    let name: String?
    var id: String { team }
}

/// An app signed with a development certificate, as this iPhone lists it.
struct PhoneApp: Decodable, Identifiable {
    let bundle, name, version: String
    var id: String { bundle }
}

struct PhoneAppIds: Decodable {
    struct Entry: Decodable, Identifiable {
        let id, identifier, name: String
        let expiry: Double?
    }
    let entries: [Entry]
    /// New App IDs Apple still accepts this week.
    let available: Int?
}

struct PhoneCertificates: Decodable {
    struct Entry: Decodable {
        let serial: String?
        let machine: String?
        let expiry: Double?
        let active, matching: Bool?
    }
    let entries: [Entry]
}

@MainActor @Observable
final class DeviceSigner {
    var enabled = UserDefaults.standard.object(forKey: "onPhone") as? Bool ?? ((try? Keychain.load()) == nil) {
        didSet { UserDefaults.standard.set(enabled, forKey: "onPhone") }
    }
    // A mistyped port used to make every check fail, so an unusable one falls back to the default.
    private nonisolated static func usable(_ port: String?) -> String {
        guard let port, let number = UInt16(port), number >= 1024 else { return "49152" }
        return port
    }
    var port = DeviceSigner.usable(UserDefaults.standard.string(forKey: "rpPort")) {
        didSet { UserDefaults.standard.set(port, forKey: "rpPort") }
    }
    var team = UserDefaults.standard.string(forKey: "phoneTeam") ?? "" {
        didSet { UserDefaults.standard.set(team, forKey: "phoneTeam"); certificates = nil; appIds = nil }
    }
    var certificates: PhoneCertificates?
    var appIds: PhoneAppIds?
    var phoneApps: [PhoneApp]?
    var paired: Bool { hasKeys && !device.isEmpty }
    var remembered = UserDefaults.standard.bool(forKey: "rememberDeveloperSession")
    var resumeIssue: String?
    private var saveSession = false
    private var attemptedResume = false
    var usbCode = ""
    var usbDeadline = Date.distantPast
    private var challenge: URL { URL.temporaryDirectory.appending(path: "LunaSetup.txt") }

    func beginUSB() throws {
        let digits = String(format: "%08d", Int.random(in: 0...99_999_999))
        let timestamp = Int(Date.now.timeIntervalSince1970)
        let proof = SHA256.hash(data: Data("LunaStore|\(timestamp)|\(digits)".utf8)).hex
        try Data("\(timestamp)|\(proof)".utf8).write(to: challenge, options: [.atomic, .completeFileProtection])
        usbCode = digits
        usbDeadline = Date.now.addingTimeInterval(300)
    }

    func endUSB() {
        try? FileManager.default.removeItem(at: challenge)
        usbCode = ""
    }
    var teams = [SigningTeam]()
    var device = ""
    var working = false
    var prompt = ""
    var numbers = [NumberOption]()
    var hasKeys = (try? DeviceKeys.load()) != nil
    /// Paired in the way that needs no VPN.
    var direct = (try? DeviceKeys.load(DeviceKeys.classic)) != nil
    var ready: Bool { hasKeys && !device.isEmpty && teams.contains { $0.team == team } }
    var received: URL { URL.temporaryDirectory.appending(path: "LunaPair.plist") }
    struct NumberOption: Identifiable, Decodable { let id: Int; let suffix: String? }
    private struct Reply<T: Decodable>: Decodable {
        let ok: T?
        let prompt, stage, error: String?
        let numbers: [NumberOption]?
    }

    private func reason(_ reply: String) -> String {
        // Some failures carry what iOS or Apple answered, after a colon.
        let parts = reply.split(separator: ":", maxSplits: 1).map(String.init)
        let code = parts.first ?? reply
        let detail = parts.count > 1 ? "\n" + parts[1] : ""
        return switch code {
        case "pair": String(localized: "Invalid or expired RemotePairing file. Pair again over USB.")
        case "direct", "port", "vpn", "rsd", "tunnel", "timeout": String(localized: "This iPhone does not answer. Turn on Wi-Fi and try again, or pair it again.") + " · \(code)"
        case "locked": String(localized: "Apple locked this account. Stop retrying: each attempt extends the lock. Unlock it at iforgot.apple.com, wait a few minutes, then sign in once.")
        case "rate": String(localized: "Apple is limiting sign-in attempts. Wait at least 30 minutes before trying again.")
        case "password": String(localized: "Apple rejected the Apple Account or password. Check them at account.apple.com before trying again, without repeating.")
        case "auth", "teams", "session": String(localized: "Check your Apple Account and sign in again.") + " · \(code)"
        case "session_save": String(localized: "Unable to update the saved session. Unlock this iPhone and try again.")
        case "cert_quota": String(localized: "Apple 7460. This team has reached its development certificate limit. No certificate was revoked.")
        case "cert_list": String(localized: "Could not read the team's certificates. Check your connection and sign in again.")
        case "cert_read", "cert_key", "cert_save": String(localized: "Unable to access the signing key in Keychain. Unlock the iPhone and retry.") + " · \(code)"
        case "cert_pending": String(localized: "Certificate requested. Wait a few minutes and check the same team again.")
        case "cert_chain", "cert_format": String(localized: "The development certificate or its chain could not be verified.") + " · \(code)"
        case "cert_request", "cert_generate", "cert_csr": String(localized: "Development certificate unavailable. No certificates were revoked.") + " · \(code)"
        case "lookup", "install": String(localized: "Installation unconfirmed") + detail
        case "apps", "uninstall": String(localized: "The connection to this iPhone was cut.") + detail
        case "revoke", "appid_delete": String(localized: "Apple refused the request.") + detail
        case "appids": String(localized: "Apple refused the App ID. The weekly limit is probably reached.") + detail
        case "appgroup": String(localized: "Apple refused the shared group LiveContainer needs.") + detail
        case "cert_export": String(localized: "The certificate could not be prepared.")
        case "protected": String(localized: "LunaStore cannot remove this app.")
        default: "LunaStore · \(code)"
        }
    }

    private func call<T: Decodable>(_ input: [String: Any], stage: ((String) -> Void)? = nil) async throws -> T? {
        try check(!working, "Busy")
        working = true
        defer { working = false }
        var bytes = try JSONSerialization.data(withJSONObject: input)
        while true {
            let data = try await NativeEngine.send(bytes)
            let result = try JSONDecoder().decode(Reply<T>.self, from: data)
            if let error = result.error { throw StoreError.invalid(reason(error)) }
            if let step = result.stage {
                stage?(step)
                bytes = Data(#"{"op":"next"}"#.utf8)
                continue
            }
            if let ask = result.prompt {
                numbers = result.numbers ?? []
                prompt = ask
                return nil
            }
            guard let ok = result.ok else { throw StoreError.invalid("Engine") }
            return ok
        }
    }

    func verify(_ input: URL? = nil) async throws {
        try check(prompt.isEmpty && !working, "Busy")
        port = Self.usable(port)
        device = ""
        let record: Data
        if let input {
            if input == received && !FileManager.default.fileExists(atPath: input.path) {
                throw StoreError.invalid(String(localized: "On Windows, choose Prepare iPhone. You can also import your own RemotePairing file. Never share it."))
            }
            let scoped = input.startAccessingSecurityScopedResource()
            defer { if scoped { input.stopAccessingSecurityScopedResource() } }
            let info = try input.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            try check(info.isRegularFile == true && info.isSymbolicLink != true &&
                      (1...524288).contains(info.fileSize ?? 0), "Pairing file")
            guard let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: input), format: nil) as? [String: Any],
                  let priv = plist["private_key"] as? Data, priv.count == 32,
                  let pub = plist["public_key"] as? Data, pub.count == 32, plist["identifier"] is String else {
                throw StoreError.invalid(reason("pair"))
            }
            let fields = plist.filter { ["private_key", "public_key", "identifier", "alt_irk"].contains($0.key) }
            record = try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
        } else {
            record = try DeviceKeys.load()
        }
        if let input {
            // Kept before the test, so a failed test does not mean pairing again.
            try DeviceKeys.store(record)
            hasKeys = true
            if input == received { try adoptClassic() }
        }
        guard let id: String = try await call(link(record).merging(["op":"local"]) { $1 }) else {
            throw StoreError.invalid("RemotePairing")
        }
        if input == received { try? FileManager.default.removeItem(at: received); endUSB() }
        device = id
    }

    private func adoptClassic() throws {
        let file = URL.temporaryDirectory.appending(path: "LunaClassic.plist")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        defer { try? FileManager.default.removeItem(at: file) }
        let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        try check(info.isRegularFile == true && info.isSymbolicLink != true &&
                  (1...524288).contains(info.fileSize ?? 0), "Pairing file")
        let data = try Data(contentsOf: file)
        let keys = ["HostID", "SystemBUID", "HostCertificate", "HostPrivateKey", "DeviceCertificate", "RootCertificate"]
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              keys.allSatisfy({ plist[$0] != nil }) else { throw StoreError.invalid(reason("pair")) }
        try DeviceKeys.store(data, DeviceKeys.classic)
        direct = true
    }

    /// What the engine needs to reach this iPhone, direct first.
    private func link(_ record: Data) -> [String: Any] {
        var out: [String: Any] = ["pair":record.base64EncodedString(), "port":port, "hosts":localAddresses()]
        if let classic = try? DeviceKeys.load(DeviceKeys.classic) { out["classic"] = classic.base64EncodedString() }
        return out
    }

    func login(_ input: [String: Any]) async throws {
        try check(!working, "Busy")
        if input["op"] as? String == "login" {
            saveSession = input["remember"] as? Bool == true
            remembered = false
            UserDefaults.standard.removeObject(forKey: "rememberDeveloperSession")
            certificates = nil
        }
        resumeIssue = nil
        teams = []
        prompt = ""
        if let values: [SigningTeam] = try await call(input) {
            teams = values
            if !values.contains(where: { $0.team == team }) { team = values.first?.team ?? "" }
            remembered = saveSession
            UserDefaults.standard.set(remembered, forKey: "rememberDeveloperSession")
        }
    }

    func resume(force: Bool = false) async {
        guard enabled, remembered, !working, prompt.isEmpty, teams.isEmpty, force || !attemptedResume else { return }
        attemptedResume = true
        saveSession = true
        do {
            try await login(["op":"resume"])
            if hasKeys && device.isEmpty { try await verify() }
        } catch { resumeIssue = error.localizedDescription }
    }

    func inspectCertificates() async throws {
        try check(prompt.isEmpty && teams.contains(where: { $0.team == team }), "Team")
        certificates = nil
        certificates = try await call(["op":"certificates","team":team])
    }

    func loadApps() async throws {
        phoneApps = try await call(manage("apps"))
    }

    func uninstall(_ bundle: String) async throws {
        let _: Bool? = try await call(manage("uninstall")
            .merging(["bundle":bundle, "own":Bundle.main.bundleIdentifier ?? ""]) { $1 })
        phoneApps?.removeAll { $0.bundle == bundle }
    }

    private func manage(_ op: String) throws -> [String: Any] {
        try check(paired, String(localized: "Pair this iPhone first."))
        return link(try DeviceKeys.load()).merging(["op":op, "device":device]) { $1 }
    }

    func loadAppIds() async throws {
        try check(prompt.isEmpty && teams.contains(where: { $0.team == team }), "Team")
        appIds = nil
        appIds = try await call(["op":"appids", "team":team])
    }

    func deleteAppId(_ id: String) async throws {
        try check(prompt.isEmpty && teams.contains(where: { $0.team == team }), "Team")
        let _: Bool? = try await call(["op":"delete_appid", "team":team, "id":id])
        try await loadAppIds()
    }

    /// Cannot be undone: every app signed with this certificate stops opening.
    func revoke(_ serial: String) async throws {
        try check(prompt.isEmpty && teams.contains(where: { $0.team == team }), "Team")
        let _: Bool? = try await call(["op":"revoke", "team":team, "serial":serial])
        try await inspectCertificates()
    }

    /// Hands LiveContainer the certificate it signs the apps inside it with. It holds the private
    /// key: the link goes to that app only, and is never logged.
    func certificateLink(team: String) async throws -> URL {
        let export = try await export(team: team)
        var link = URLComponents()
        link.scheme = "livecontainer"
        link.host = "certificate"
        link.queryItems = [URLQueryItem(name: "cert", value: export.p12),
                           URLQueryItem(name: "password", value: export.password)]
        guard let url = link.url else { throw StoreError.invalid("Engine") }
        return url
    }

    /// Puts the certificate where the LiveContainer built into LunaStore reads it.
    func shareWithContainer() async throws {
        // The team that installed LunaStore: the shared group is its own.
        let team = (LocalPlan.profile()?["TeamIdentifier"] as? [String])?.first ?? ""
        let group = "group.com.SideStore.SideStore." + team
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil,
              let shared = UserDefaults(suiteName: group) else {
            throw StoreError.invalid(String(localized: "Renew LunaStore once to open apps without installing them."))
        }
        // Signed out, a certificate shared earlier still works.
        if teams.isEmpty && shared.data(forKey: "LCCertificateData") != nil { return }
        let export = try await export(team: team)
        guard let p12 = Data(base64Encoded: export.p12) else { throw StoreError.invalid("Engine") }
        shared.set(p12, forKey: "LCCertificateData")
        shared.set(export.password, forKey: "LCCertificatePassword")
        shared.set(Date.now, forKey: "LCCertificateUpdateDate")
    }

    private struct Export: Decodable { let p12, password: String }

    private func export(team: String) async throws -> Export {
        try check(prompt.isEmpty && teams.contains(where: { $0.team == team }),
                  String(localized: "Check your Apple Account and sign in again."))
        let export: Export? = try await call(["op":"export", "team":team])
        guard let export else { throw StoreError.invalid("Engine") }
        return export
    }

    func signOut() async throws {
        try check(prompt.isEmpty && !working, "Busy")
        let _: Bool? = try await call(["op":"logout"])
        remembered = false
        saveSession = false
        resumeIssue = nil
        UserDefaults.standard.removeObject(forKey: "rememberDeveloperSession")
        teams = []
        team = ""
    }

    func forget() async throws {
        try check(prompt.isEmpty && !working, "Busy")
        endUSB()
        try DeviceKeys.clear()
        if FileManager.default.fileExists(atPath: received.path) { try FileManager.default.removeItem(at: received) }
        device = ""
        hasKeys = false
        direct = false
    }

    func install(_ plan: LocalPlan, stage: @escaping (String) -> Void) async throws -> Receipt {
        try check(ready && plan.job.team == team && plan.device == device && prompt.isEmpty, "Signing identity changed")
        let payload = link(try DeviceKeys.load()).merging(["op":"install",
            "device":device, "team":team, "path":plan.app.path, "targets":plan.job.parts.map(\.target),
            "selfRenewal":plan.job.parts.first?.original == "app.lunastore.lunastore" && plan.job.parts.first?.target == Bundle.main.bundleIdentifier]) { $1 }
        guard let receipt: Receipt = try await call(payload, stage: stage) else { throw StoreError.invalid("Receipt") }
        let expected = plan.job.parts.map(\.target)
        try check(receipt.team == team
                  && receipt.profiles.map(\.id) == (receipt.noExtensions == true ? Array(expected.prefix(1)) : expected)
                  && receipt.profiles.allSatisfy { $0.expiry > Date.now.timeIntervalSince1970 && $0.certificate.validDigest },
                  String(localized: "Installation unconfirmed"))
        return receipt
    }
}
