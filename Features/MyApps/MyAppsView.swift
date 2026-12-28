import SwiftUI

struct MyAppsView: View {
    @Environment(Store.self) var store
    @State private var importing = false
    var body: some View {
        @Bindable var model = store
        NavigationStack {
            VStack(spacing: 16) {
                if let item = store.ownUpdate { SelfUpdateCard(item: item) }
                if store.signer.enabled { OwnCard() }
                if !store.updates.isEmpty { UpdatesCard() }
                SectionTitle(title: "Installed", detail: "A free signature lasts 7 days.")
                if store.managed.isEmpty {
                    ContentUnavailableView {
                        Label("No apps yet", systemImage: "square.grid.2x2")
                    } description: {
                        Text("Pick one on the Apps tab.")
                    } actions: {
                        Button("Browse apps") { store.selected = 4 }.buttonStyle(.glassProminent)
                    }.card()
                } else {
                    ForEach(store.managed) { app in AppCard(app: app) }
                    Button { Task { await store.refresh(store.managed) } } label: {
                        Label("Renew all", systemImage: "arrow.triangle.2.circlepath").frame(maxWidth: .infinity)
                    }.buttonStyle(.glass).disabled(store.busy)
                }
                ImportCard { importing = true }
                if Container.included { ContainerCard() }
                NavigationLink { PhoneAppsView() } label: {
                    HStack {
                        Label("Apps and certificates", systemImage: "trash")
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }.card()
                }.buttonStyle(.plain)
                NavigationLink { ActivityView() } label: {
                    HStack {
                        Label("History", systemImage: "clock.arrow.circlepath")
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }.card()
                }.buttonStyle(.plain)
            }
            .page()
            .navigationTitle("My Apps")
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar { Button("Install an IPA file", systemImage: "plus") { importing = true }.disabled(store.busy) }
            .refreshable { await store.sync(); await store.checkOwn() }
            .ipaImporter($importing)
            .operationBanner()
        }
        .fullScreenCover(isPresented: $model.showContainer) { ContainerScreen().storeErrors() }
    }
}

/// LiveContainer, built into LunaStore: apps open inside it without being installed.
@MainActor enum Container {
    private static var type: NSObject.Type? { NSClassFromString("LunaContainer") as? NSObject.Type }
    static var included: Bool { type != nil }
    static func controller() -> UIViewController? {
        send("viewController")?.takeUnretainedValue() as? UIViewController
    }
    static func open(_ link: URL) { _ = send("open:", link as NSURL) }
    private static func send(_ name: String, _ argument: Any? = nil) -> Unmanaged<AnyObject>? {
        (type as AnyObject as? NSObjectProtocol)?.perform(NSSelectorFromString(name), with: argument)
    }
}

private struct ContainerCard: View {
    @Environment(Store.self) var store
    var body: some View {
        Button { Task { await store.openContainer() } } label: {
            HStack {
                Label("Open without installing", systemImage: "shippingbox")
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }.card()
        }.buttonStyle(.plain).disabled(store.busy || store.signer.working)
    }
}

private struct ContainerScreen: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("LunaStore", systemImage: "chevron.backward") { dismiss() }.buttonStyle(.glass)
                Spacer()
            }.padding(.horizontal)
            ContainerHost().ignoresSafeArea(edges: .bottom)
        }
    }
}

private struct ContainerHost: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController { Container.controller() ?? UIViewController() }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}

private struct ExpiryLabel: View {
    let expiry: Date
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let days = max(0, Int(ceil(expiry.timeIntervalSince(context.date) / 86400)))
            Label {
                if days == 0 { Text("Expired") } else { Text("Signed for \(days) more days") }
            } icon: {
                Image(systemName: days <= 2 ? "clock.badge.exclamationmark" : "checkmark.seal.fill")
            }
            .font(.caption.bold())
            .foregroundStyle(days <= 2 ? Color.orange : Color.green)
        }
    }
}

private struct OwnCard: View {
    @Environment(Store.self) var store
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: "moon.stars.fill").font(.title2).foregroundStyle(.white)
                    .frame(width: 56, height: 56).background(LinearGradient.night, in: .rect(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text("LunaStore").font(.headline)
                    Text("Version \(Store.version) (\(Store.build))").font(.caption).foregroundStyle(.secondary)
                    if let expiry = store.ownExpiry { ExpiryLabel(expiry: expiry) }
                }
                Spacer(minLength: 0)
                if let seed = store.seed {
                    Button("Renew") { Task { await store.prepare(input: seed, quiet: true) } }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).disabled(store.busy)
                }
            }
            if store.seed == nil {
                Explain(text: "To renew it here, install it from the PC.")
            }
        }.card()
    }
}

private struct AppCard: View {
    @Environment(Store.self) var store
    let app: Tracked
    var body: some View {
        if let data = app.record {
            VStack(spacing: 10) {
                HStack(spacing: 14) {
                    NavigationLink { TechnicalView(app: app) } label: {
                        HStack(spacing: 14) {
                            Icon(url: data.icon)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(data.name).font(.headline)
                                Text(data.version).font(.caption).foregroundStyle(.secondary)
                                ExpiryLabel(expiry: app.expiry)
                            }
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Button("Renew") { Task { await store.refresh([app]) } }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).disabled(store.busy)
                }
                if let listing = store.update(app) {
                    Divider()
                    HStack {
                        Text("Version \(listing.latest.version) is available").font(.subheadline)
                        Spacer()
                        InstallButton(item: listing)
                    }
                }
                if app.bundle == "com.kdt.livecontainer" && store.signer.enabled {
                    Divider()
                    CertificateButton(team: data.receipt.team)
                }
            }.card()
        }
    }
}

private struct CertificateButton: View {
    @Environment(Store.self) var store
    @Environment(\.openURL) private var openURL
    let team: String
    @State private var confirm = false
    var body: some View {
        Button("Send my certificate") { confirm = true }
            .disabled(store.busy || store.signer.working)
            .confirmationDialog("LiveContainer gets the key that signs apps in your name, so it can open apps inside it.",
                                isPresented: $confirm, titleVisibility: .visible) {
                Button("Send to LiveContainer") {
                    Task {
                        do {
                            openURL(try await store.signer.certificateLink(team: team)) { opened in
                                if !opened { store.error = String(localized: "LiveContainer did not open.") }
                            }
                        } catch { store.report(error) }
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
    @State private var deleting = false
    var body: some View {
        List {
            if let data = app.record {
                Section(data.name) {
                    LabeledContent("Version", value: data.version + " (" + data.build + ")")
                    LabeledContent("Installed on", value: app.installed.formatted())
                    LabeledContent("Last renewal", value: app.refreshed.formatted())
                    LabeledContent("Signature expires", value: app.expiry.formatted())
                }
                if let listing = store.listing(app) {
                    NavigationLink("View in the store") { ListingDetail(item: listing) }
                }
                Section {
                    Button("Reinstall") { Task { await store.refresh([app], reinstall: true) } }.disabled(store.busy)
                    Button("Stop tracking", role: .destructive) { confirm = true }.disabled(store.busy)
                    if store.signer.enabled && store.signer.paired {
                        Button("Delete from iPhone", role: .destructive) { deleting = true }
                            .disabled(store.busy || store.signer.working)
                    }
                }
                Section {
                    DisclosureGroup("Technical details") {
                        LabeledContent("Bundle ID", value: app.bundle)
                        LabeledContent("Team", value: data.receipt.team)
                        Text(data.digest).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                Profiles(receipt: data.receipt)
            }
        }
        .navigationTitle("Details")
        .confirmationDialog("The app and its data are erased from this iPhone.", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete app", role: .destructive) { Task { await store.delete(app); dismiss() } }
        }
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
            VStack(spacing: 16) {
                VStack(spacing: 10) {
                    Icon(url: item.listing?.icon, size: 96)
                    Text(item.audit.name).font(.title.bold()).multilineTextAlignment(.center)
                    Text("Version \(item.audit.version) (\(item.audit.build))").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 12) {
                    if let source = item.listing {
                        Explain(text: "Source: \(source.source)", symbol: "square.stack.3d.up")
                    } else {
                        Explain(text: "A file you picked", symbol: "doc")
                    }
                    if approval.local != nil {
                        Explain(text: "Signed and installed by this iPhone", symbol: "signature")
                    } else {
                        Explain(text: "Signed by your computer", symbol: "desktopcomputer")
                    }
                    Explain(text: "Notifications or widgets may not work", symbol: "puzzlepiece")
                    if item.listing?.latest.hash != nil {
                        Explain(text: "Verified against the publisher", symbol: "checkmark.shield")
                    } else {
                        Explain(text: "Not verified: install with care", symbol: "exclamationmark.triangle")
                    }
                }.card()
                DisclosureGroup("Technical details") {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("Team", value: approval.job.team)
                        LabeledContent("Device suffix", value: approval.job.device)
                        Text(item.digest).font(.caption.monospaced()).textSelection(.enabled)
                        ForEach(approval.job.parts, id: \.original) { part in
                            Divider()
                            Text(part.original).font(.subheadline.bold())
                            LabeledContent("New App ID", value: part.target)
                            Tags(values: part.privacy + part.entitlements + part.configured)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                }.card()
            }
            .page()
            .safeAreaInset(edge: .bottom) {
                Button { Task { await store.respond(true) } } label: {
                    Text("Install").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
                }.buttonStyle(.glassProminent).padding(.horizontal, 22).padding(.bottom, 8)
            }
            .navigationTitle("Before installing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { Task { await store.respond(false) } }
            } }
        }
    }
}
