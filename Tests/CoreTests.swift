import Foundation
import XCTest
@testable import LunaCore

final class CoreTests: XCTestCase {
    let origin = "https://example.org/source.json"
    let legacy = """
    {"name":"Library","apps":[{"name":"Book","bundleIdentifier":"org.test.book",
    "developerName":"Test","version":"1.0","downloadURL":"https://example.org/book.ipa"}]}
    """

    func testLegacy() throws {
        let app = try XCTUnwrap(Catalog.parse(Data(legacy.utf8), origin: origin).apps.first)
        XCTAssertEqual(app.latest.version, "1.0")
        XCTAssertTrue(app.latest.newer(than: "0.9", build: "3"))
        XCTAssertFalse(app.latest.newer(than: "1.10", build: "1"))
    }

    func testValidation() {
        for invalid in ["http://test.org", "file:///tmp/x", "https://name:pw@test.org", ""] {
            XCTAssertThrowsError(try Catalog.secure(invalid))
        }
        for text in [legacy.replacingOccurrences(of: "https:", with: "http:"),
                     legacy.replacingOccurrences(of: "org.test.book", with: "../"),
                     legacy.replacingOccurrences(of: "\"version\"", with: "\"sha256\":\"bad\",\"version\"")] {
            XCTAssertThrowsError(try Catalog.parse(Data(text.utf8), origin: origin))
        }
    }

    func testPairing() throws {
        let digest = String(repeating: "f", count: 64)
        let code = "https://my-mac.local:8743|\(digest)|\(digest)"
        XCTAssertEqual(try Pairing(code).token, digest)
        XCTAssertThrowsError(try Pairing(code.replacingOccurrences(of: ".local", with: ".org")))
        XCTAssertThrowsError(try Pairing(code + "x"))
        for host in ["192.168.1.15", "172.16.0.4", "172.31.5.33", "10.0.0.1"] {
            XCTAssertNoThrow(try Pairing(code.replacingOccurrences(of: "my-mac.local", with: host)))
        }
        for host in ["172.32.0.1", "172.15.0.1", "127.0.0.1", "8.8.8.8", "192.168.2.400", "10.0.0.2.example.com"] {
            XCTAssertThrowsError(try Pairing(code.replacingOccurrences(of: "my-mac.local", with: host)))
        }
    }

    func testRefresh() {
        let now = Date()
        XCTAssertTrue(RefreshPolicy.due(now, now: now))
        XCTAssertFalse(RefreshPolicy.due(now.addingTimeInterval(49 * 3600), now: now))
        XCTAssertEqual(RefreshPolicy.next([], retry: true, now: now), now.addingTimeInterval(3600))
    }

    func testRejectUnconfirmed() {
        let job = Job(id: "a", stage: "done", digest: "a", binding: "b", team: "c", device: "d",
                      parts: [], receipt: nil, error: nil)
        XCTAssertThrowsError(try job.confirmed(for: job))
    }

    func testReceiptBinding() throws {
        let part = Component(original: "org.test", target: "app.local.apps.org.test",
                             privacy: [], entitlements: [], configured: [])
        let profile = Profile(id: part.target, uuid: "test", certificate: "leaf",
                              expiry: Date.now.addingTimeInterval(3600).timeIntervalSince1970)
        let receipt = Receipt(team: "team", profiles: [profile])
        func job(_ stage: String, _ hash: String) -> Job {
            Job(id: String(repeating: "0", count: 32), stage: stage, digest: hash,
                binding: String(repeating: "a", count: 64), team: "team", device: "device",
                parts: [part], receipt: stage == "done" ? receipt : nil, error: nil)
        }
        let review = job("review", "h")
        try review.validate(bundle: "org.test", hash: "h")
        XCTAssertThrowsError(try job("done", "other").confirmed(for: review))
        XCTAssertEqual(try job("done", "h").confirmed(for: review).profiles.first?.id, part.target)
    }

    func testScreenshotsFillASourceThatHasNone() throws {
        let bytes = Data(legacy.utf8)
        XCTAssertEqual(try Catalog.parse(bytes, origin: Catalog.defaults[0]).apps.first?.screenshots.count, 5)
        XCTAssertEqual(try Catalog.parse(bytes, origin: origin).apps.first?.screenshots, [])
    }

    func testEachDefaultSourceIsSeededOnce() {
        XCTAssertEqual(Catalog.unseeded(nil, seededBefore: false), Catalog.defaults)
        XCTAssertEqual(Catalog.unseeded(nil, seededBefore: true), Array(Catalog.defaults.dropFirst(2)))
        XCTAssertEqual(Catalog.unseeded(Catalog.defaults, seededBefore: true), [])
    }

    func testPublishedIPA() throws {
        guard let path = ProcessInfo.processInfo.environment["LUNA_FIXTURES"] else {
            throw XCTSkip("Set LUNA_FIXTURES to the directory of verified downloads")
        }
        for name in ["Drivecord", "Sona"] {
            let data = try Data(contentsOf: URL(fileURLWithPath: "\(path)/\(name).json"))
            let listing = try XCTUnwrap(Catalog.parse(data, origin: origin).apps.first)
            let package = try PackageAudit.read(URL(fileURLWithPath: "\(path)/\(name).ipa"))
            XCTAssertEqual(package.bundle, listing.bundle)
            XCTAssertEqual(package.version, listing.latest.version)
        }
    }
}
