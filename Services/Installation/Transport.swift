import Foundation
import CryptoKit
import Security

typealias ProgressSink = @Sendable (Double?) -> Void

private final class TransportDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    let pairing: Pairing?
    let limit: Int64
    let progress: ProgressSink

    init(_ pairing: Pairing? = nil, limit: Int64 = 1_073_741_824, progress: @escaping ProgressSink) {
        self.pairing = pairing
        self.limit = limit
        self.progress = progress
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard let pairing else { return (.performDefaultHandling, nil) }
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host.lowercased() == pairing.base.host?.lowercased(), space.port == pairing.base.port,
              let trust = space.serverTrust, let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first, SHA256.hash(data: SecCertificateCopyData(leaf) as Data).hex == pairing.pin,
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil)
        else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard pairing == nil, let url = request.url, (try? Catalog.secure(url.absoluteString)) != nil
        else { return nil }
        return request
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit {
            downloadTask.cancel()
        } else {
            progress(totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        progress(totalBytesExpectedToSend > 0 ? Double(totalBytesSent) / Double(totalBytesExpectedToSend) : nil)
    }
}

enum PublicNetwork {
    static func download(_ url: URL, limit: Int64, progress: @escaping ProgressSink) async throws -> URL {
        let delegate = TransportDelegate(limit: limit, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (file, response) = try await session.download(from: url, delegate: delegate)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        do {
            try check(status == 200, "HTTP \(status)")
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            try check(size > 0 && size <= limit, "Download size")
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    static func catalog(_ origin: String) async throws -> Feed {
        let file = try await download(Catalog.secure(origin), limit: 8_388_608) { _ in }
        defer { try? FileManager.default.removeItem(at: file) }
        return try Catalog.parse(Data(contentsOf: file), origin: origin)
    }
}

struct Bridge: Sendable {
    let pair: Pairing

    func call<T: Decodable & Sendable>(_ route: String, verb: String = "GET", candidate: Candidate? = nil,
                                      progress: @escaping ProgressSink = { _ in }) async throws -> T {
        let delegate = TransportDelegate(pair, progress: progress)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 900
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: pair.base.appending(path: route))
        req.httpMethod = verb
        req.setValue("Bearer " + pair.token, forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        if let candidate {
            req.setValue(candidate.digest, forHTTPHeaderField: "X-SHA256")
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            (data, response) = try await session.upload(for: req, fromFile: candidate.file, delegate: delegate)
        } else {
            (data, response) = try await session.data(for: req)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            let error = try? JSONDecoder().decode([String: String].self, from: data)
            throw StoreError.invalid("HTTP \(status) · " + (error?["error"] ?? "LunaStore"))
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func discard(_ job: Job) async {
        let _: Job? = try? await call("jobs/" + job.id, verb: "DELETE")
    }
}
