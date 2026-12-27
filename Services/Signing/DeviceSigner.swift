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
    static func query() -> [String: Any] {
        var q = Keychain.query()
        q[kSecAttrAccount as String] = "local-remote-pairing"
        return q
    }

    static func load() throws -> Data {
        var q = query()
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let bytes = item as? Data else {
            throw StoreError.invalid(String(localized: "Import the pairing file first."))
        }
        return bytes
    }

    static func store(_ data: Data) throws {
        let q = query()
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(q as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(q.merging(attributes) { $1 } as CFDictionary, nil)
        }
        try check(status == errSecSuccess, "Keychain \(status)")
    }

    static func clear() throws {
        let status = SecItemDelete(query() as CFDictionary)
        try check(status == errSecSuccess || status == errSecItemNotFound, "Keychain \(status)")
    }
}

struct SigningTeam: Decodable, Identifiable {
    let team: String
    let name: String?
    var id: String { team }
}

struct PhoneCertificates: Decodable {
    struct Entry: Decodable {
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
        didSet { UserDefaults.standard.set(team, forKey: "phoneTeam"); certificates = nil }
    }
    var certificates: PhoneCertificates?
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
    var ready: Bool { hasKeys && !device.isEmpty && teams.contains { $0.team == team } }
    var received: URL { URL.temporaryDirectory.appending(path: "LunaPair.plist") }
    struct NumberOption: Identifiable, Decodable { let id: Int; let suffix: String? }
    private struct Reply<T: Decodable>: Decodable {
        let ok: T?
        let prompt, stage, error: String?
        let numbers: [NumberOption]?
    }

    private func reason(_ code: String) -> String {
        switch code {
        case "pair": String(localized: "Invalid or expired RemotePairing file. Pair again over USB.")
        case "port", "vpn", "rsd", "tunnel", "timeout": String(localized: "Check Wi-Fi, LocalDevVPN and the RemotePairing port.") + " · \(code)"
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
        case "lookup", "install": String(localized: "Installation unconfirmed")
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
        guard let id: String = try await call(["op":"local", "pair":record.base64EncodedString(), "port":port]) else {
            throw StoreError.invalid("RemotePairing")
        }
        if let input {
            try DeviceKeys.store(record)
            hasKeys = true
            if input == received { try FileManager.default.removeItem(at: input); endUSB() }
        }
        device = id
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
    }

    func install(_ plan: LocalPlan, stage: @escaping (String) -> Void) async throws -> Receipt {
        try check(ready && plan.job.team == team && plan.device == device && prompt.isEmpty, "Signing identity changed")
        let payload: [String: Any] = ["op":"install", "pair":try DeviceKeys.load().base64EncodedString(),
            "device":device, "port":port, "team":team, "path":plan.app.path, "targets":plan.job.parts.map(\.target),
            "selfRenewal":plan.job.parts.first?.original == "app.lunastore.lunastore" && plan.job.parts.first?.target == Bundle.main.bundleIdentifier]
        guard let receipt: Receipt = try await call(payload, stage: stage) else { throw StoreError.invalid("Receipt") }
        try check(receipt.team == team && receipt.profiles.map(\.id) == plan.job.parts.map(\.target)
                  && receipt.profiles.allSatisfy { $0.expiry > Date.now.timeIntervalSince1970 && $0.certificate.validDigest },
                  String(localized: "Installation unconfirmed"))
        return receipt
    }
}
