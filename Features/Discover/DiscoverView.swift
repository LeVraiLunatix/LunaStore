import SwiftUI

private extension Listing {
    var tagline: String { subtitle ?? (summary.isEmpty ? developer : summary) }
    var color: Color {
        guard let hex = tint?.trimmingCharacters(in: ["#"]), hex.count == 6, let value = Int(hex, radix: 16)
        else { return Color(red: 0.36, green: 0.22, blue: 0.78) }
        return Color(red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }
    var isFresh: Bool { latest.day.map { $0.timeIntervalSinceNow > -14 * 86400 } ?? false }
}

private extension Release {
    var day: Date? { try? Date(String(date.prefix(10)), strategy: .iso8601.year().month().day()) }
}

private extension Store {
    /// The source's own picks first, then the most recently updated.
    var editorial: [Listing] {
        let recent = listings.sorted { $0.latest.date > $1.latest.date }
        let picked = recent.filter { item in
            sources.contains { $0.origin == item.origin && $0.feed?.featured.contains(item.bundle) == true }
        }
        return picked + recent.filter { item in !picked.contains { $0.id == item.id } }
    }
}

/// Settings live behind the profile button, as in the App Store.
private struct Account: ViewModifier {
    @Environment(Store.self) private var store
    func body(content: Content) -> some View {
        content.toolbar {
            Button("Settings", systemImage: store.signer.enabled && !store.signer.ready
                   ? "person.crop.circle.badge.exclamationmark" : "person.crop.circle") { store.showSettings = true }
        }
    }
}

extension View {
    func accountButton() -> some View { modifier(Account()) }
}

/// What a tab shows before any app is known.
private struct NothingYet: View {
    @Environment(Store.self) private var store
    var body: some View {
        if !store.syncing.isEmpty {
            ProgressView("Loading your sources").padding(.top, 60)
        } else {
            ContentUnavailableView {
                Label("No apps yet", systemImage: "moon.stars")
            } description: {
                Text("Add a source.")
            } actions: {
                Button("Add a source") { store.selected = 2 }.buttonStyle(.glassProminent)
            }
        }
    }
}

struct DiscoverView: View {
    @Environment(Store.self) private var store

    var body: some View {
        NavigationStack {
            let items = store.editorial
            LazyVStack(spacing: 22) {
                if store.signer.enabled && !store.signer.ready { SetupCard() }
                if let item = store.ownUpdate { SelfUpdateCard(item: item) }
                ForEach(Array(items.prefix(5).enumerated()), id: \.element.id) { index, item in
                    StoryCard(item: item, eyebrow: index == 0 ? "Featured" : (item.isFresh ? "Just updated" : "Discover"))
                }
                if items.isEmpty { NothingYet() }
            }
            .page()
            .navigationTitle("Today")
            .navigationSubtitle(Text(Date.now, format: .dateTime.weekday(.wide).day().month(.wide)))
            .toolbarTitleDisplayMode(.inlineLarge)
            .accountButton()
            .refreshable { await store.sync(); await store.checkOwn() }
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
            Text("Only once.")
                .font(.subheadline).foregroundStyle(.secondary)
            row("Sign in to your Apple Account", !signer.teams.isEmpty)
            row("Pair this iPhone over USB", !signer.device.isEmpty)
            Button { store.showPhoneSetup = true } label: { Text("Continue").frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent)
        }
        .card()
    }

    private func row(_ text: LocalizedStringKey, _ done: Bool) -> some View {
        Label {
            Text(text).foregroundStyle(done ? .secondary : .primary)
        } icon: {
            Image(systemName: done ? "checkmark.circle.fill" : "circle").foregroundStyle(done ? Color.green : Color.lunar)
        }.font(.subheadline)
    }
}

/// The app's first screenshot, or its icon on its own color when the source gives none.
private struct Artwork: View {
    let item: Listing
    var icon: CGFloat = 120
    var body: some View {
        LinearGradient(colors: [item.color, item.color.mix(with: .black, by: 0.6)], startPoint: .top, endPoint: .bottom)
            .overlay {
                if let shot = item.screenshots.first {
                    AsyncImage(url: shot) { $0.resizable().scaledToFill() } placeholder: { ProgressView() }
                } else {
                    ZStack {
                        Icon(url: item.icon, size: icon * 2).blur(radius: 46).opacity(0.55)
                        Icon(url: item.icon, size: icon).shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                    }
                }
            }
            .clipped()
    }
}

private struct StoryCard: View {
    let item: Listing
    let eyebrow: LocalizedStringKey
    var body: some View {
        VStack(spacing: 0) {
            NavigationLink { ListingDetail(item: item) } label: {
                Artwork(item: item, icon: 132)
                    .frame(height: 320)
                    .overlay(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(eyebrow).font(.footnote.bold()).textCase(.uppercase).opacity(0.75)
                            Text(item.name).font(.title.bold()).lineLimit(2)
                        }
                        .foregroundStyle(.white).shadow(radius: 8).padding(20)
                    }
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
            HStack(spacing: 12) {
                Icon(url: item.icon, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.subheadline.bold()).lineLimit(1)
                    Text(item.tagline).font(.caption).opacity(0.75).lineLimit(2).minimumScaleFactor(0.85)
                }
                Spacer(minLength: 0)
                InstallButton(item: item).tint(.white)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(item.color.mix(with: .black, by: 0.7))
        }
        .clipShape(.rect(cornerRadius: 26))
        .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
    }
}

struct AppsView: View {
    @Environment(Store.self) private var store

    var body: some View {
        NavigationStack {
            let items = store.editorial
            let recent = items.sorted { $0.latest.date > $1.latest.date }
            let categories = Set(items.compactMap(\.category)).sorted()
            VStack(spacing: 24) {
                if items.isEmpty {
                    NothingYet()
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(items.prefix(6)) { Banner(item: $0) }
                        }.scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.viewAligned)
                    .scrollClipDisabled()
                    Divider()
                    VStack(spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("New and updated").font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.7)
                            Spacer()
                            NavigationLink("See all") { AppList(title: "All apps", items: recent) }
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(Array(stride(from: 0, to: min(recent.count, 18), by: 3)), id: \.self) { start in
                                    rows(Array(recent[start..<min(start + 3, recent.count)]))
                                        .containerRelativeFrame(.horizontal)
                                }
                            }.scrollTargetLayout()
                        }
                        .scrollTargetBehavior(.viewAligned)
                        .scrollClipDisabled()
                    }
                    if !categories.isEmpty {
                        Divider()
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Categories").font(.title2.bold()).padding(.bottom, 6)
                            ForEach(categories, id: \.self) { category in
                                NavigationLink {
                                    AppList(title: LocalizedStringKey(category.capitalized),
                                            items: recent.filter { $0.category == category })
                                } label: {
                                    HStack {
                                        Text(LocalizedStringKey(category.capitalized)).font(.title3).foregroundStyle(Color.lunar)
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                                    }.padding(.vertical, 10).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Divider()
                            }
                        }
                    }
                }
            }
            .shelfPage()
            .navigationTitle("Apps")
            .toolbarTitleDisplayMode(.inlineLarge)
            .accountButton()
            .refreshable { await store.sync() }
            .operationBanner()
        }
    }

    private func rows(_ items: [Listing]) -> some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                ListingRow(item: item)
                if item.id != items.last?.id { Divider().padding(.leading, 76) }
            }
        }
    }
}

private struct Banner: View {
    let item: Listing
    var body: some View {
        NavigationLink { ListingDetail(item: item) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.source).font(.caption.bold()).textCase(.uppercase).foregroundStyle(Color.lunar)
                Text(item.name).font(.title3).lineLimit(1)
                Text(item.tagline).font(.title3).foregroundStyle(.secondary).lineLimit(1)
                Artwork(item: item, icon: 96)
                    .frame(height: 210)
                    .clipShape(.rect(cornerRadius: 14))
                    .padding(.top, 6)
            }
            .containerRelativeFrame(.horizontal)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct AppList: View {
    let title: LocalizedStringKey
    let items: [Listing]
    var body: some View {
        List(items) { ListingRow(item: $0) }
            .listStyle(.plain)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .operationBanner()
    }
}

struct SearchView: View {
    @Environment(Store.self) private var store
    @State private var search = ""

    var body: some View {
        NavigationStack {
            let items = store.editorial.filter {
                search.isEmpty || [$0.name, $0.developer, $0.summary, $0.source, $0.category ?? ""]
                    .joined(separator: " ").localizedCaseInsensitiveContains(search)
            }
            List {
                if !items.isEmpty {
                    Section(search.isEmpty ? "Suggestions" : "Results") {
                        ForEach(items) { ListingRow(item: $0) }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if items.isEmpty && !search.isEmpty { ContentUnavailableView.search(text: search) }
                else if items.isEmpty { NothingYet() }
            }
            .navigationTitle("Search")
            .searchable(text: $search, prompt: "App or developer")
            .operationBanner()
        }
    }
}

struct ListingDetail: View {
    let item: Listing

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                Icon(url: item.icon, size: 116)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(.title2.bold()).lineLimit(2)
                    Text(item.tagline).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 6)
                    HStack {
                        InstallButton(item: item)
                        Spacer()
                        if let url = URL(string: item.origin) {
                            ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                                .accessibilityLabel("Share")
                        }
                    }
                }.frame(minHeight: 116, alignment: .top)
            }
            Divider()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    fact("Version", item.latest.version) {
                        if let day = item.latest.day { Text(day, format: .dateTime.day().month()) }
                    }
                    if let size = item.latest.size, size > 0 {
                        rule
                        fact("Size", (Double(size) / 1_000_000).formatted(.number.precision(.fractionLength(0...1)))) {
                            Text("MB")
                        }
                    }
                    rule
                    fact("Developer", nil, symbol: "person.crop.square") { Text(item.developer) }
                    rule
                    fact("Source", nil, symbol: "square.stack.3d.up") { Text(item.source) }
                    if let minimum = item.latest.minimum {
                        rule
                        fact("iOS", minimum) { Text("or later") }
                    }
                }
            }.scrollClipDisabled()
            Divider()
            if let notes = item.latest.notes, !notes.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text("What’s new").font(.title2.bold())
                    Spacer()
                    NavigationLink("Version history") { VersionHistory(item: item) }.font(.subheadline)
                }
                Text("Version \(item.latest.version)").font(.subheadline).foregroundStyle(.secondary)
                More(text: notes)
                Divider()
            }
            if !item.screenshots.isEmpty {
                Text("Preview").font(.title2.bold())
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(item.screenshots, id: \.self) { url in
                            AsyncImage(url: url) { phase in
                                if let image = phase.image { image.resizable().scaledToFit() }
                                else if phase.error != nil { Image(systemName: "photo.badge.exclamationmark") }
                                else { ProgressView().frame(width: 200) }
                            }
                            .frame(height: 430).clipShape(.rect(cornerRadius: 22))
                            .accessibilityLabel("Screenshot")
                        }
                    }
                }.scrollClipDisabled()
                Divider()
            }
            if !item.summary.isEmpty {
                More(text: item.summary)
                Divider()
            }
            Text("Information").font(.title2.bold())
            VStack(spacing: 0) {
                information("Developer", item.developer)
                information("Source", item.source)
                if let category = item.category {
                    information("Category", String(localized: String.LocalizationValue(category.capitalized)))
                }
                if let minimum = item.latest.minimum { information("Minimum iOS", minimum) }
                information("Identifier", item.bundle)
            }
            DisclosureGroup("Safety and details") {
                VStack(alignment: .leading, spacing: 8) {
                    Explain(text: "Only install apps you trust.", symbol: "exclamationmark.shield")
                    Text(item.origin).font(.caption).textSelection(.enabled)
                    if let hash = item.latest.hash { Text(hash).font(.caption.monospaced()).textSelection(.enabled) }
                    Text("Declared permissions").font(.subheadline.bold())
                    if item.permissions.isEmpty && item.entitlements.isEmpty { Text("None declared by the source") }
                    Tags(values: item.permissions + item.entitlements)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
        }
        .shelfPage()
        .navigationBarTitleDisplayMode(.inline)
        .operationBanner()
    }

    private var rule: some View { Divider().frame(height: 44) }

    private func fact(_ title: LocalizedStringKey, _ value: String?, symbol: String = "",
                      @ViewBuilder below: () -> some View) -> some View {
        VStack(spacing: 5) {
            Text(title).font(.caption2.bold()).textCase(.uppercase)
            if let value { Text(value).font(.title3.bold()) }
            else { Image(systemName: symbol).font(.title3) }
            below().font(.caption)
        }
        .foregroundStyle(.secondary).lineLimit(1)
        .frame(minWidth: 92).padding(.horizontal, 8)
    }

    private func information(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 16)
                Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
            }.font(.subheadline).padding(.vertical, 11)
            Divider()
        }
    }
}

/// Three lines, then "more".
private struct More: View {
    let text: String
    @State private var open = false
    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(text).font(.callout).lineLimit(open ? nil : 3).frame(maxWidth: .infinity, alignment: .leading)
            if !open && text.count > 120 { Button("more") { open = true }.font(.callout) }
        }
    }
}

private struct VersionHistory: View {
    let item: Listing
    var body: some View {
        List(Array(item.versions.enumerated()), id: \.offset) { _, release in
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(release.version).font(.headline)
                    Spacer()
                    if let day = release.day { Text(day, format: .dateTime.day().month().year()).foregroundStyle(.secondary) }
                }.font(.subheadline)
                if let notes = release.notes { Text(notes).font(.callout) }
            }.padding(.vertical, 4)
        }
        .listStyle(.plain)
        .navigationTitle("Version history")
        .navigationBarTitleDisplayMode(.inline)
    }
}
