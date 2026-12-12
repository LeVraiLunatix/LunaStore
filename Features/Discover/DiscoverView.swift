import SwiftUI

struct DiscoverView: View {
    @Environment(Store.self) private var store
    @State private var search = ""
    @State private var category: String?

    private var results: [Listing] {
        store.listings.filter {
            (category == nil || category == $0.category) &&
            (search.isEmpty || [$0.name, $0.developer, $0.summary, $0.bundle].joined(separator: " ").localizedCaseInsensitiveContains(search))
        }.sorted { $0.latest.date > $1.latest.date }
    }

    var body: some View {
        NavigationStack {
            let items = results
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if items.isEmpty {
                        if !store.syncing.isEmpty {
                            ProgressView().frame(maxWidth: .infinity)
                        } else if store.listings.isEmpty {
                            ContentUnavailableView {
                                Label("No apps yet", systemImage: "moon.stars")
                            } actions: {
                                Button("Manage sources") { store.selected = 1 }
                            }
                        } else { ContentUnavailableView.search(text: search) }
                    }
                    if search.isEmpty, category == nil, let lead = items.first(where: { item in
                        store.sources.contains { $0.origin == item.origin && $0.feed?.featured.contains(item.bundle) == true }
                    }) ?? items.first {
                        NavigationLink { ListingDetail(item: lead) } label: {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Label("Spotlight", systemImage: "sparkles")
                                            .font(.subheadline.bold()).foregroundStyle(Color.lunar)
                                        Text(lead.name).font(.largeTitle.bold())
                                    }
                                    Spacer()
                                    Icon(url: lead.icon, size: 78)
                                }
                                Text(lead.summary).lineLimit(3).foregroundStyle(.secondary)
                                HStack {
                                    if lead.source == lead.name {
                                        Text(lead.latest.version)
                                    } else { Text(lead.source) }
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                }.font(.caption.bold())
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(22)
                            .background(Color.lunar.opacity(0.09), in: .rect(cornerRadius: 28))
                        }.buttonStyle(.plain)
                    }
                    let categories = Set(store.listings.compactMap(\.category)).sorted()
                    if !categories.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                Button("All") { category = nil }.buttonStyle(.bordered)
                                    .tint(category == nil ? Color.lunar : .secondary)
                                ForEach(categories, id: \.self) { value in
                                    Button(value == "utilities" ? String(localized: "Utilities") : value.capitalized) {
                                        category = value
                                    }.buttonStyle(.bordered)
                                        .tint(category == value ? Color.lunar : .secondary)
                                }
                            }.buttonBorderShape(.capsule)
                        }
                    }
                    if !search.isEmpty || category != nil {
                        group("Results", items)
                    } else {
                        group("New releases", items.filter { $0.versions.count == 1 })
                        group("Recently updated", items.filter { $0.versions.count > 1 })
                        let fresh = items.filter { item in !store.apps.contains { $0.bundle == item.bundle } }
                        if items.count > 2 {
                            let liked = Set(store.apps.compactMap { store.listing($0)?.category })
                            group("Recommended", Array(fresh.sorted {
                                liked.contains($0.category ?? "") && !liked.contains($1.category ?? "")
                            }.prefix(3)))
                        }
                    }
                }.padding(.horizontal, 20).padding(.bottom, 30)
            }
            .navigationTitle("Discover")
            .searchable(text: $search, prompt: "App or developer")
            .refreshable { await store.sync() }
        }
    }

    @ViewBuilder private func group(_ name: LocalizedStringKey, _ items: [Listing]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(name).font(.title2.bold())
                ForEach(items) { item in ListingRow(item: item); Divider() }
            }
        }
    }
}

struct ListingDetail: View {
    let item: Listing
    var body: some View {
        List {
            Section {
                HStack(spacing: 18) {
                    Icon(url: item.icon, size: 92)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.name).font(.title.bold())
                        Text(item.developer).foregroundStyle(.secondary)
                        InstallButton(item: item)
                    }
                }
                Text(item.summary)
                LabeledContent("Source", value: item.source)
                Text(item.origin).font(.caption).textSelection(.enabled)
                if let size = item.latest.size {
                    LabeledContent("Download", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                }
                if let minimum = item.latest.minimum { LabeledContent("Minimum iOS", value: minimum) }
                if let hash = item.latest.hash { Text(hash).font(.caption.monospaced()).textSelection(.enabled) }
            }
            if !item.screenshots.isEmpty {
                Section("Screenshots") {
                    ScrollView(.horizontal) {
                        HStack(spacing: 12) {
                            ForEach(item.screenshots, id: \.self) { url in
                                AsyncImage(url: url) { phase in
                                    if let image = phase.image { image.resizable().scaledToFit() }
                                    else if phase.error != nil { Image(systemName: "photo.badge.exclamationmark") }
                                    else { ProgressView() }
                                }
                                    .frame(height: 340).clipShape(.rect(cornerRadius: 18))
                                    .accessibilityLabel("Screenshot")
                            }
                        }
                    }
                }
            }
            Section("Declared permissions") {
                if item.permissions.isEmpty && item.entitlements.isEmpty { Text("None declared by the source") }
                Tags(values: item.permissions + item.entitlements)
            }
            Section("Version history") {
                ForEach(Array(item.versions.enumerated()), id: \.offset) { _, release in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(release.version + " · " + release.date).font(.headline)
                        if let notes = release.notes { Text(notes).font(.callout).foregroundStyle(.secondary) }
                    }
                }
            }
        }.navigationBarTitleDisplayMode(.inline)
    }
}
