import SwiftUI
import UniformTypeIdentifiers

struct MyAppsView: View {
    @Environment(Store.self) var store
    @State private var importing = false
    var body: some View {
        NavigationStack {
            List {
                if store.signer.enabled {
                    Section {
                        NavigationLink { PhoneSetup() } label: { Label("Sign on iPhone", systemImage: "iphone") }
                        if let seed = Bundle.main.url(forResource: "LunaSeed", withExtension: "ipa") {
                            Button("Renew LunaStore", systemImage: "arrow.triangle.2.circlepath") {
                                Task { await store.prepare(input: seed) }
                            }.disabled(store.busy)
                        }
                    } footer: { Text("Keep Wi-Fi and LocalDevVPN connected. No computer needed.") }
                }
                if store.apps.isEmpty {
                    ContentUnavailableView {
                        Label("No managed apps", systemImage: "square.grid.2x2")
                    } description: {
                        Text("Only confirmed installations appear here.")
                    } actions: {
                        Button("Import IPA") { importing = true }.disabled(store.busy)
                    }
                } else {
                    Button("Refresh all", systemImage: "arrow.triangle.2.circlepath") {
                        Task { await store.refresh(store.apps) }
                    }.disabled(store.busy)
                }
                if store.active != nil { OperationProgress() }
                ForEach(store.apps) { app in
                    if let data = app.record {
                        Section {
                            NavigationLink {
                                TechnicalView(app: app)
                            } label: {
                                HStack(spacing: 14) {
                                    Icon(url: data.icon)
                                    VStack(alignment: .leading) {
                                        Text(data.name).font(.headline)
                                        Text(data.version).font(.caption).foregroundStyle(.secondary)
                                        Text(app.bundle).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            TimelineView(.periodic(from: .now, by: 60)) { context in
                                let seconds = app.expiry.timeIntervalSince(context.date)
                                let days = max(0, Int(ceil(seconds / 86400)))
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        if days == 0 { Label("Expired", systemImage: "clock.badge.exclamationmark") }
                                        else {
                                            Label("Signed", systemImage: "checkmark.seal")
                                            Spacer()
                                            Text("\(days) days left")
                                        }
                                    }.font(.subheadline.bold())
                                    ProgressView(value: max(0, min(1, seconds / max(1, app.expiry.timeIntervalSince(app.refreshed)))))
                                        .accessibilityLabel("Remaining validity")
                                }
                                .foregroundStyle(days <= 2 ? Color.orange : Color.lunar)
                                .tint(days <= 2 ? Color.orange : Color.lunar)
                            }
                            HStack {
                                Button("Refresh") { Task { await store.refresh([app]) } }
                                Spacer()
                                if let listing = store.update(app) { InstallButton(item: listing) }
                            }.buttonStyle(.borderless).disabled(store.busy)
                        }
                    }
                }
            }
            .navigationTitle("My Apps")
            .toolbar { Button("Import IPA", systemImage: "plus") { importing = true }.disabled(store.busy) }
            .refreshable { await store.sync() }
            .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data]) { result in
                switch result {
                case .success(let url): Task { await store.prepare(input: url) }
                case .failure(let error): store.report(error)
                }
            }
        }
    }
}

struct TechnicalView: View {
    @Environment(Store.self) var store
    @Environment(\.dismiss) var dismiss
    let app: Tracked
    @State private var confirm = false
    var body: some View {
        List {
            if let data = app.record {
                Section(data.name) {
                    LabeledContent("Version", value: data.version + " (" + data.build + ")")
                    LabeledContent("Bundle ID", value: app.bundle)
                    LabeledContent("Installed", value: app.installed.formatted())
                    LabeledContent("Refreshed", value: app.refreshed.formatted())
                    LabeledContent("Signature expires", value: app.expiry.formatted())
                    LabeledContent("Team", value: data.receipt.team)
                    Text(data.digest).font(.caption.monospaced()).textSelection(.enabled)
                }
                Profiles(receipt: data.receipt)
                if let listing = store.listing(app) {
                    NavigationLink("View listing") { ListingDetail(item: listing) }
                }
                Button("Reinstall") { Task { await store.refresh([app], reinstall: true) } }.disabled(store.busy)
                Button("Stop tracking", role: .destructive) { confirm = true }.disabled(store.busy)
            }
        }
        .navigationTitle("Details")
        .confirmationDialog("The app stays on your iPhone. Delete it from the Home Screen if needed.", isPresented: $confirm, titleVisibility: .visible) {
            Button("Stop tracking", role: .destructive) { dismiss(); store.forget(app) }
        }
    }
}

struct Profiles: View {
    let receipt: Receipt
    var body: some View {
        ForEach(receipt.profiles, id: \.id) { profile in
            Section("Provisioning profile") {
                LabeledContent("App ID", value: profile.id)
                LabeledContent("UUID", value: profile.uuid)
                LabeledContent("Signature expires", value: Date(timeIntervalSince1970: profile.expiry).formatted())
                LabeledContent("Certificate", value: profile.certificate)
            }.font(.footnote).textSelection(.enabled)
        }
    }
}

struct ReviewView: View {
    @Environment(Store.self) var store
    let approval: Approval
    var body: some View {
        NavigationStack {
            let item = approval.candidate
            List {
                Section {
                    Label(item.audit.name + " · " + item.audit.version, systemImage: "app.badge.checkmark").font(.headline)
                    if let source = item.listing {
                        Text(source.origin).font(.caption)
                        Text(source.latest.download.host ?? "").font(.caption)
                    } else { Text("Files") }
                    LabeledContent("Team", value: approval.job.team)
                    LabeledContent("Device suffix", value: approval.job.device)
                    if item.listing?.latest.hash != nil {
                        Label("SHA-256 verified", systemImage: "checkmark.shield")
                    } else {
                        Label("No publisher checksum. Only install software you trust.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    Text(item.digest).font(.caption.monospaced()).textSelection(.enabled)
                }
                if !item.audit.privacy.isEmpty {
                    Section("Privacy requests") { Tags(values: item.audit.privacy) }
                }
                if let source = item.listing {
                    Section("Declared permissions") { Tags(values: source.permissions + source.entitlements) }
                }
                ForEach(approval.job.parts, id: \.original) { part in
                    Section(part.original) {
                        LabeledContent("New App ID", value: part.target)
                        Tags(values: part.privacy)
                        if !part.entitlements.isEmpty {
                            Text("Original entitlements").font(.headline)
                            Tags(values: part.entitlements)
                        }
                        Text("Additional signing capabilities").font(.headline)
                        if part.configured.isEmpty { Text("None") }
                        Tags(values: part.configured)
                    }
                }
                Section {
                    if approval.local != nil {
                        Text("This iPhone will request profiles from Apple and sign locally with basic development rights. Original entitlements are not copied. Installing over a matching ID may replace an app.")
                    } else {
                        Text("Your computer will sign this build for development. Missing capabilities may affect the app. Installing over a matching ID can replace an existing app.")
                    }
                    Button("Sign and install") { Task { await store.respond(true) } }
                        .buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Review IPA")
            .toolbar { ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { Task { await store.respond(false) } }
            } }
        }
    }
}
