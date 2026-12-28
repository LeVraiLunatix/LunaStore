import Network
import SwiftUI

@MainActor @Observable
final class LocalDevVPNManager {
    let endpoint = URL(string: "localdevvpn://enable")!
    var available = false
    var testing = false
    var result = ""

    func detect() {
        available = UIApplication.shared.canOpenURL(endpoint)
    }

    func reachable() async -> Bool { await Probe().run() == nil }

    func connect() async {
        if !(await UIApplication.shared.open(endpoint)) {
            result = String(localized: "LocalDevVPN unavailable")
        }
    }

    func probe() async {
        guard !testing else { return }
        testing = true
        defer { testing = false }
        detect()
        for attempt in 0...1 {
            let message = await Probe().run()
            if message == nil {
                result = String(localized: "TCP reachable. Pairing has not been tested.")
                return
            }
            result = message ?? ""
            if attempt == 0 { try? await Task.sleep(for: .seconds(1)) }
        }
    }
}

// Callback and timeout share one serial queue. Only finish() resumes the continuation.
private final class Probe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "LunaStore.VPN")
    private let socket = NWConnection(host: "10.7.0.1", port: 49152, using: .tcp)
    private var completion: CheckedContinuation<String?, Never>?

    func run() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                completion = continuation
                socket.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready: self?.finish(nil)
                    case .failed(let error): self?.finish(error.localizedDescription)
                    default: break
                    }
                }
                socket.start(queue: queue)
                queue.asyncAfter(deadline: .now() + 4) { [self] in
                    finish(String(localized: "TCP timeout"))
                }
            }
        }
    }

    private func finish(_ message: String?) {
        guard let completion else { return }
        self.completion = nil
        socket.cancel()
        completion.resume(returning: message)
    }
}
