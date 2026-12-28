import SwiftUI

struct DiscoverView: View {
    @Environment(Store.self) private var store
    @State private var search = ""
    @State private var importing = false
    @State private var help = false

    private var results: [Listing] {
        store.listings.filter {
            search.isEmpty || [$0.name, $0.developer, $0.summary, $0.bundle].joined(separator: " ")
                .localizedCaseInsensitiveContains(search)
        }.sorted { $0.latest.date > $1.latest.date }
    }

    var body: some View {
        NavigationStack {
            let items = results
            LazyVStack(spacing: 16) {
                if search.isEmpty {
                    if store.signer.enabled && !store.signer.ready { SetupCard() }
                    if let item = store.ownUpdate { SelfUpdateCard(item: item) }
                    if !store.updates.isEmpty { UpdatesCard() }
                    if let lead = items.first(where: { item in
                        store.sources.contains { $0.origin == item.origin && $0.feed?.featured.contains(item.bundle) == true }
                    }) ?? items.first {
                        FeaturedCard(item: lead)
                    }
                    ImportCard { importing = true }
                }
                if !items.isEmpty {
                    SectionTitle(title: "All apps", detail: "From your sources. Tap an app to learn more.")
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            ListingRow(item: item)
                            if item.id != items.last?.id { Divider().padding(.leading, 74) }
                        }
                    }.card()
                } else if !store.syncing.isEmpty {
                    ProgressView("Loading your sources").padding(.top, 30)
                } else if store.listings.isEmpty {
                    ContentUnavailableView {
                        Label("No apps yet", systemImage: "moon.stars")
                    } description: {
                        Text("Add a source to see its apps here.")
                    } actions: {
                        Button("Add a source") { store.selected = 2 }.buttonStyle(.glassProminent)
                    }
                } else { ContentUnavailableView.search(text: search) }
            }
            .page()
            .navigationTitle("Home")
            .searchable(text: $search, prompt: "App or developer")
            .refreshable { await store.sync(); await store.checkOwn() }
            .toolbar { Button("How it works", systemImage: "questionmark.circle") { help = true } }
            .sheet(isPresented: $help) {
                NavigationStack {
                    HelpView().toolbar { Button("Done") { help = false } }
                }
            }
            .ipaImporter($importing)
            .operationBanner()
        }
    }
}

private struct SetupCard: View {
    @Environment(Store.self) private var store
    var body: some View {
        let signer = store.signer
        VStack(alignment: .leading, spacing: 12) {
            Text("Finish setting up").font(.title3.bold())
            Text("Three things, once. After that your iPhone installs apps on its own.")
                .font(.subheadline).foregroundStyle(.secondary)
            row("Sign in with your Apple Account", !signer.teams.isEmpty)
            row("Turn on LocalDevVPN", store.vpn.available)
            row("Pair this iPhone over USB", !signer.device.isEmpty)
            Button { store.showPhoneSetup = true } label: { Text("Continue setup").frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent)
        }
        .card()
        .onAppear { store.vpn.detect() }
    }

    private func row(_ text: LocalizedStringKey, _ done: Bool) -> some View {
        Label {
            Text(text).foregroundStyle(done ? .secondary : .primary)
        } icon: {
            Image(systemName: done ? "checkmark.circle.fill" : "circle").foregroundStyle(done ? Color.green : Color.lunar)
        }.font(.subheadline)
    }
}

private struct FeaturedCard: View {
    let item: Listing
    var body: some View {
        NavigationLink {
            ListingDetail(item: item)
        } label: {
            VStack(alignment: .leading, spacing: 14) {
                Text("Featured").font(.caption.bold()).textCase(.uppercase).opacity(0.75)
                HStack(spacing: 14) {
                    Icon(url: item.icon, size: 68)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).font(.title.bold())
                        Text(item.developer).font(.subheadline).opacity(0.8)
                    }
                    Spacer(minLength: 0)
                }
                if !item.summary.isEmpty {
                    Text(item.summary).font(.subheadline).lineLimit(2).multilineTextAlignment(.leading).opacity(0.9)
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(LinearGradient.night, in: .rect(cornerRadius: 28))
        }.buttonStyle(.plain)
    }
}

struct ListingDetail: View {
    let item: Listing
    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 12) {
                Icon(url: item.icon, size: 112)
                VStack(spacing: 3) {
                    Text(item.name).font(.largeTitle.bold()).multilineTextAlignment(.center)
                    Text(item.developer).foregroundStyle(.secondary)
                }
                InstallButton(item: item).controlSize(.large)
            }.frame(maxWidth: .infinity)
            HStack {
                fact("Version", item.latest.version)
                if let size = item.latest.size, size > 0 {
                    Divider()
                    fact("Size", ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                }
                Divider()
                fact("Source", item.source)
            }.card()
            if let notes = item.latest.notes, !notes.isEmpty {
                SectionTitle(title: "What’s new")
                Text(notes).font(.callout).card()
            }
            if !item.summary.isEmpty {
                SectionTitle(title: "About")
                Text(item.summary).font(.callout).card()
            }
            if !item.screenshots.isEmpty {
                SectionTitle(title: "Screenshots")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(item.screenshots, id: \.self) { url in
                            AsyncImage(url: url) { phase in
                                if let image = phase.image { image.resizable().scaledToFit() }
                                else if phase.error != nil { Image(systemName: "photo.badge.exclamationmark") }
                                else { ProgressView() }
                            }
                            .frame(height: 380).clipShape(.rect(cornerRadius: 20))
                            .accessibilityLabel("Screenshot")
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                DisclosureGroup("Safety and technical details") {
                    VStack(alignment: .leading, spacing: 8) {
                        Explain(text: "Only install apps from people you trust.", symbol: "exclamationmark.shield")
                        Text(item.origin).font(.caption).textSelection(.enabled)
                        if let minimum = item.latest.minimum { LabeledContent("Minimum iOS", value: minimum) }
                        if let hash = item.latest.hash { Text(hash).font(.caption.monospaced()).textSelection(.enabled) }
                        Text("Declared permissions").font(.subheadline.bold())
                        if item.permissions.isEmpty && item.entitlements.isEmpty { Text("None declared by the source") }
                        Tags(values: item.permissions + item.entitlements)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                }
                Divider()
                DisclosureGroup("Version history") {
                    ForEach(Array(item.versions.enumerated()), id: \.offset) { _, release in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(release.version + " · " + String(release.date.prefix(10))).font(.subheadline.bold())
                            if let notes = release.notes { Text(notes).font(.footnote).foregroundStyle(.secondary) }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    }
                }
            }.card()
        }
        .page()
        .navigationBarTitleDisplayMode(.inline)
        .operationBanner()
    }

    private func fact(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption2.bold()).textCase(.uppercase).foregroundStyle(.secondary)
            Text(value).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity)
    }
}
