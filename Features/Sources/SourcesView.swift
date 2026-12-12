import SwiftUI

struct SourcesView: View {
    @Environment(Store.self) var store
    @State private var input = ""
    @State private var adding = false
    var body: some View {
        NavigationStack {
            List {
                ForEach(store.sources) { source in
                    Section {
                        NavigationLink {
                            List {
                                Text(source.origin).font(.caption).textSelection(.enabled)
                                ForEach(source.feed?.apps ?? []) { ListingRow(item: $0) }
                            }.navigationTitle(source.feed?.name ?? "HTTPS")
                        } label: {
                            HStack(spacing: 14) {
                                Icon(url: source.feed?.icon)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(source.feed?.name ?? URL(string: source.origin)?.host ?? source.origin).bold()
                                    if let text = source.feed?.summary { Text(text).font(.caption).lineLimit(3) }
                                    if let feed = source.feed {
                                        Label(String(feed.apps.count), systemImage: "square.grid.2x2").font(.caption)
                                    }
                                }
                            }
                        }
                        if let issue = source.issue {
                            Label(issue, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                        }
                        HStack {
                            if let date = source.lastSync {
                                Text(date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if store.syncing.contains(source.origin) { ProgressView() }
                            else {
                                Button("Sync") { Task { await store.sync(source) } }.buttonStyle(.borderless)
                            }
                        }
                    }.swipeActions {
                        if !store.syncing.contains(source.origin) {
                            Button("Remove", role: .destructive) { store.remove(source) }
                        }
                    }
                }
                if store.sources.isEmpty { ContentUnavailableView("No sources", systemImage: "square.stack.3d.up") }
            }
            .navigationTitle("Sources")
            .refreshable { await store.sync() }
            .toolbar {
                Button("Sync all", systemImage: "arrow.clockwise") { Task { await store.sync() } }
                Button("Add source", systemImage: "plus") { adding = true }
            }
            .sheet(isPresented: $adding) {
                NavigationStack {
                    Form {
                        TextField("HTTPS URL", text: $input).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        PasteButton(payloadType: String.self) { values in input = values.first ?? "" }
                        Label("A source can distribute malicious software. Check the publisher and URL first.", systemImage: "exclamationmark.shield")
                        Button("Add source") {
                            let url = input
                            input = ""
                            adding = false
                            Task { await store.add(url) }
                        }.disabled(input.isEmpty)
                    }
                    .navigationTitle("Add source")
                    .toolbar { Button("Cancel") { adding = false } }
                }.presentationDetents([.medium, .large])
            }
        }
    }
}
