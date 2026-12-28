import SwiftUI

/// What is sideloaded on this iPhone and the certificate that signs it: delete one to make room.
struct PhoneAppsView: View {
    @Environment(Store.self) private var store
    @State private var removing: PhoneApp?
    @State private var revoking: PhoneCertificates.Entry?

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
