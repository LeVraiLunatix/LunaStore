import SwiftUI

/// What is sideloaded on this iPhone and the certificate that signs it: delete one to make room.
struct PhoneAppsView: View {
    @Environment(Store.self) private var store
    @State private var removing: PhoneApp?
    @State private var revoking: PhoneCertificates.Entry?
    @State private var deletingId: PhoneAppIds.Entry?

    var body: some View {
        let signer = store.signer
        List {
            Section {
                if !signer.paired {
                    Button("Pair this iPhone first.") { store.showPhoneSetup = true }
                } else if let apps = signer.phoneApps {
                    if apps.isEmpty { Text("No sideloaded apps") }
                    ForEach(apps) { row($0) }
                } else if signer.working {
                    ProgressView()
                } else {
                    Button("Try again") { run { try await signer.loadApps() } }
                }
            } header: { Text("On this iPhone") }
              footer: { Text("A free account allows 3 apps at once, LunaStore included.") }
            Section {
                if signer.teams.isEmpty {
                    Button("Sign in to your Apple Account") { store.showPhoneSetup = true }
                } else if let report = signer.certificates {
                    if report.entries.isEmpty { Text("No development certificates found.") }
                    ForEach(Array(report.entries.enumerated()), id: \.offset) { _, entry in certificate(entry) }
                } else {
                    Button("Show certificates") { run { try await signer.inspectCertificates() } }
                }
            } header: { Text("Certificates") }
              footer: { Text("Revoking frees no app place: delete an app for that.") }
            Section {
                if signer.teams.isEmpty {
                    Button("Sign in to your Apple Account") { store.showPhoneSetup = true }
                } else if let report = signer.appIds {
                    if let available = report.available { Text("New App IDs left this week: \(available)") }
                    ForEach(report.entries) { appId($0) }
                } else {
                    Button("Show App IDs") { run { try await signer.loadAppIds() } }
                }
            } header: { Text("App IDs") }
              footer: { Text("A free account registers about 10 a week. Deleting one may not give the place back: each frees itself on its date.") }
        }
        .disabled(store.busy || signer.working)
        .overlay { if signer.working { ProgressView().controlSize(.large).padding(28).glassEffect() } }
        .navigationTitle("Apps and certificates")
        .navigationBarTitleDisplayMode(.inline)
        .task { if signer.paired && !signer.working { run { try await signer.loadApps() } } }
        .alert("Delete \(removing?.name ?? "")?", isPresented: present($removing), presenting: removing) { app in
            Button("Delete app", role: .destructive) { Task { await store.delete(app) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("The app and its data are erased from this iPhone.") }
        .alert("Delete this App ID?", isPresented: present($deletingId), presenting: deletingId) { entry in
            Button("Delete", role: .destructive) { run { try await signer.deleteAppId(entry.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The app using it cannot be renewed without registering a new one, which counts against the weekly limit.")
        }
        .alert("Revoke this certificate?", isPresented: present($revoking), presenting: revoking) { entry in
            Button("Revoke", role: .destructive) { run { try await signer.revoke(entry.serial ?? "") } }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text(entry.matching == true
                 ? "LunaStore and every app signed with it stop opening. You will have to reinstall LunaStore from the PC. This cannot be undone."
                 : "Every app signed with it stops opening, including apps installed by other tools. This cannot be undone.")
        }
    }

    private func row(_ app: PhoneApp) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.headline).lineLimit(1)
                Text(app.version).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if app.bundle == Bundle.main.bundleIdentifier {
                Text("This app").font(.footnote).foregroundStyle(.secondary)
            } else {
                Button("Delete", role: .destructive) { removing = app }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
    }

    private func appId(_ entry: PhoneAppIds.Entry) -> some View {
        let own = Bundle.main.bundleIdentifier ?? ""
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.name).font(.headline).lineLimit(1)
                Text(verbatim: entry.identifier).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                if let expiry = entry.expiry {
                    Text("Frees itself on \(Date(timeIntervalSince1970: expiry).formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            // LunaStore and its extensions: without them it could not renew itself.
            if entry.identifier == own || entry.identifier.hasPrefix(own + ".") {
                Text("This app").font(.footnote).foregroundStyle(.secondary)
            } else {
                Button("Delete", role: .destructive) { deletingId = entry }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
    }

    private func certificate(_ entry: PhoneCertificates.Entry) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.machine?.isEmpty == false ? entry.machine! : "Apple Development")
                    .font(.headline).lineLimit(1)
                if entry.matching == true { Text("Used by LunaStore").font(.caption).foregroundStyle(Color.lunar) }
                if let expiry = entry.expiry {
                    Text(Date(timeIntervalSince1970: expiry), style: .date).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if entry.serial != nil {
                Button("Revoke", role: .destructive) { revoking = entry }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
    }

    private func present<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        Task { do { try await action() } catch { store.report(error) } }
    }
}
