import Foundation
import SwiftData

extension Store {
    private func start(_ action: String, _ name: String) -> Event {
        let event = Event(action, name)
        context.insert(event)
        events.insert(event, at: 0)
        active = event
        save()
        return event
    }

    private func move(_ step: String) {
        if active?.stages.last != step { active?.stages.append(step) }
        stage = step
        fraction = nil
        save()
    }

    private func sink() -> ProgressSink {
        let current = stage
        let date = active?.started
        return { [weak self] value in
            Task { @MainActor in
                guard let self, self.stage == current, self.active?.started == date else { return }
                self.fraction = value.map { min(1, max(0, $0)) }
            }
        }
    }

    private func finish(_ state: String, failure: Error? = nil, silent: Bool = false) {
        active?.outcome = state
        if let failure {
            active?.issue = Self.message(failure)
            if !silent { report(failure) }
        }
        active = nil
        fraction = nil
        stage = ""
        review = nil
        save()
        schedule()
    }

    func prepare(_ listing: Listing? = nil, input: URL? = nil) async {
        guard !busy else { return }
        if signer.enabled && !signer.ready {
            showPhoneSetup = true
            return
        }
        let updating = apps.contains { $0.bundle == listing?.bundle }
        let event = start(updating ? "update" : "install", listing?.name ?? "IPA")
        do {
            let bridge = try signingRoute()
            let candidate: Candidate
            if let listing {
                move("download")
                let file = try await PublicNetwork.download(listing.latest.download, limit: 1_073_741_824, progress: sink())
                defer { try? FileManager.default.removeItem(at: file) }
                move("audit")
                candidate = try await ArchiveVault.shared.stage(file, listing: listing)
            } else if let input {
                move("audit")
                candidate = try await ArchiveVault.shared.stage(input, listing: nil)
            } else { throw StoreError.invalid("IPA") }
            event.label = candidate.audit.name
            review = try await request(candidate, bridge)
            move("review")
        } catch { finish("failed", failure: error) }
    }

    private func signingRoute() throws -> Bridge? {
        if signer.enabled {
            try check(signer.ready && !signer.working, String(localized: "Set up iPhone signing in Settings first."))
            return nil
        }
        return try Bridge(pair: Keychain.load())
    }

    private func request(_ candidate: Candidate, _ bridge: Bridge?) async throws -> Approval {
        try check(!events.contains { $0.review?.bundle == candidate.audit.bundle },
                  String(localized: "Resolve the pending operation in Activity first."))
        guard let bridge else {
            let plan = try await ArchiveVault.shared.plan(candidate, team: signer.team, device: signer.device)
            if let previous = apps.first(where: { $0.bundle == candidate.audit.bundle })?.record,
               previous.receipt.team != plan.job.team || previous.receipt.profiles.first?.id != plan.job.parts.first?.target {
                plan.clear()
                throw StoreError.invalid(String(localized: "Signing identity changed"))
            }
            return Approval(candidate: candidate, bridge: nil, job: plan.job, local: plan)
        }
        move("upload")
        let job: Job = try await bridge.call("review", verb: "POST", candidate: candidate, progress: sink())
        do {
            try job.validate(bundle: candidate.audit.bundle, hash: candidate.digest)
            if let current = Bundle.main.bundleIdentifier, job.parts.contains(where: { $0.target == current }) {
                let original = candidate.audit.bundle
                let windowsSelf = original == "app.lunastore.lunastore"
                    && current == "ls.\(job.team.lowercased()).\(original)"
                try check(candidate.listing == nil && (original == current || windowsSelf), "LunaStore · Files")
            }
            if let previous = apps.first(where: { $0.bundle == candidate.audit.bundle })?.record {
                try check(previous.receipt.team == job.team && previous.receipt.profiles.first?.id == job.parts.first?.target,
                          String(localized: "Signing identity changed"))
            }
        } catch {
            await bridge.discard(job)
            throw error
        }
        return Approval(candidate: candidate, bridge: bridge, job: job)
    }

    func respond(_ accept: Bool) async {
        guard let review else { return }
        self.review = nil
        if !accept {
            move("cancelled")
            await review.discard()
            try? FileManager.default.removeItem(at: review.candidate.file)
            finish("cancelled")
            return
        }
        do { try await commit(review) }
        catch { finish("failed", failure: error) }
    }

    private func commit(_ approval: Approval) async throws {
        let previous = apps.first { $0.bundle == approval.candidate.audit.bundle }?.record
        let pending = approval.pending(previous: previous)
        if let plan = approval.local {
            defer { plan.clear() }
            move("provision")
            let receipt = try await signer.install(plan) { [weak self] stage in self?.move(stage) }
            try await record(pending, receipt)
            finish("done")
            return
        }
        guard let bridge = approval.bridge else { throw StoreError.invalid("Route") }
        active?.pending = try JSONEncoder().encode(pending)
        try context.save()
        move("queued")
        try await follow(pending, bridge: bridge, submit: true)
    }

    private func follow(_ pending: Pending, bridge: Bridge, submit: Bool) async throws {
        let path = "jobs/" + pending.job.id
        var send = submit
        var errors = 0
        for _ in 0..<900 {
            try Task.checkCancellation()
            let result: Job
            do {
                result = try await bridge.call(path, verb: send ? "POST" : "GET")
                errors = 0
            } catch let error as URLError where errors < 2 && error.code != .cancelled {
                errors += 1
                try await Task.sleep(for: .seconds(2))
                continue
            }
            send = false
            if ["failed", "cancelled"].contains(result.stage) {
                active?.pending = nil
                throw StoreError.invalid(result.error ?? result.stage)
            }
            if result.stage == "done" {
                let receipt = try result.confirmed(for: pending.job)
                try await record(pending, receipt)
                finish("done")
                return
            }
            try check(["queued", "provision", "sign", "package", "install"].contains(result.stage),
                      String(localized: "Installation unconfirmed"))
            if stage != result.stage { move(result.stage) }
            try await Task.sleep(for: .seconds(1))
        }
        throw URLError(.timedOut)
    }

    private func record(_ pending: Pending, _ receipt: Receipt) async throws {
        guard let expiration = receipt.profiles.map(\.expiry).min() else {
            throw StoreError.invalid("Profile")
        }
        let record = Managed(name: pending.name, version: pending.version, build: pending.build,
                             digest: pending.job.digest, binding: pending.job.binding, origin: pending.origin,
                             icon: pending.icon, receipt: receipt)
        let bytes = try JSONEncoder().encode(record)
        let app = apps.first(where: { $0.bundle == pending.bundle }) ?? Tracked(pending.bundle)
        if app.modelContext == nil {
            context.insert(app)
            apps.append(app)
        }
        app.details = bytes
        app.refreshed = .now
        app.expiry = Date(timeIntervalSince1970: expiration)
        app.fileName = pending.fileName
        apps.sort { $0.expiry < $1.expiry }
        active?.pending = nil
        try context.save()
        do { try await Reminders.set(id: app.bundle, name: pending.name, expiry: app.expiry) }
        catch { report(error) }
    }

    func recover(_ event: Event, silent: Bool = false) async {
        guard !busy, let pending = event.review else { return }
        active = event
        event.outcome = "running"
        event.issue = nil
        do { try await follow(pending, bridge: Bridge(pair: Keychain.load()), submit: false) }
        catch { finish("interrupted", failure: error, silent: silent) }
    }

    func refresh(_ batch: [Tracked], background: Bool = false, reinstall: Bool = false) async {
        guard !busy else { return }
        draining = true
        defer { draining = false; waiting = []; schedule() }
        retry = false
        waiting = batch.map(\.bundle)
        while let id = waiting.first {
            guard !Task.isCancelled else { retry = true; break }
            waiting.removeFirst()
            guard let app = apps.first(where: { $0.bundle == id }), let record = app.record else { continue }
            _ = start(reinstall ? "reinstall" : "refresh", record.name)
            do {
                let bridge = try signingRoute()
                move("audit")
                let candidate = try await ArchiveVault.shared.stage(app.file, listing: nil,
                                                                    expected: record.digest, cached: true)
                let approval = try await request(candidate, bridge)
                guard approval.job.binding == record.binding else {
                    await approval.discard()
                    throw StoreError.invalid(String(localized: "Signing configuration changed. Review the IPA again."))
                }
                try await commit(approval)
                if RefreshPolicy.due(app.expiry) { retry = true }
            } catch {
                retry = true
                finish("failed", failure: error, silent: background)
            }
        }
    }

    func background() async {
        guard !busy, UserDefaults.standard.bool(forKey: "autoRefresh") else { return }
        await signer.resume(force: true)
        if signer.enabled && !signer.working && signer.hasKeys && signer.device.isEmpty && !signer.teams.isEmpty {
            try? await signer.verify()
        }
        retry = true
        schedule()
        for event in events where event.pending != nil && !Task.isCancelled {
            await recover(event, silent: true)
        }
        await refresh(apps.filter { RefreshPolicy.due($0.expiry) }, background: true)
    }
}
