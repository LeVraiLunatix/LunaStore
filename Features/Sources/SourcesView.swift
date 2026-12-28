import SwiftUI

struct SourcesView: View {
    @Environment(Store.self) var store
    @State private var input = ""
    @State private var adding = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.sources) { source in row(source) }
                    Button("Add a source", systemImage: "plus.circle.fill") { adding = true }
                } footer: {
                    Text("Swipe a source to remove it.")
                }
            }
            .navigationTitle("Sources")
            .toolbarTitleDisplayMode(.inlineLarge)
            .contentMargins(.top, 8, for: .scrollContent)
            #if targetEnvironment(simulator)
            .onAppear { adding = ProcessInfo.processInfo.environment["LUNA_TAB"] == "add" }
            #endif
            .refreshable { await store.sync() }
            .toolbar {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.sync() } }
                Button("Add a source", systemImage: "plus") { adding = true }
            }
            .sheet(isPresented: $adding) { sheet }
            .operationBanner()
        }
    }

    private func row(_ source: Repository) -> some View {
        NavigationLink {
            VStack(spacing: 14) {
                VStack(spacing: 0) {
                    ForEach(source.feed?.apps ?? []) { ListingRow(item: $0) }
                }.card()
                Text(source.origin).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .page()
            .navigationTitle(source.feed?.name ?? "HTTPS")
            .operationBanner()
        } label: {
            HStack(spacing: 14) {
                Icon(url: source.feed?.icon, size: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.feed?.name ?? URL(string: source.origin)?.host ?? source.origin).font(.headline)
                    if store.syncing.contains(source.origin) {
                        Text("Refreshing…").font(.caption).foregroundStyle(.secondary)
                    } else if let issue = source.issue {
                        Label(issue, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    } else if let feed = source.feed {
                        Text(feed.apps.count == 1 ? LocalizedStringKey("1 app") : LocalizedStringKey("\(feed.apps.count) apps")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(.vertical, 4)
        }
        .swipeActions {
            if !store.syncing.contains(source.origin) {
                Button("Remove", role: .destructive) { store.remove(source) }
            }
        }
    }

    private var sheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://…/source.json", text: $input)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    PasteButton(payloadType: String.self) { values in input = values.first ?? "" }
                } header: {
                    Text("Source address")
                } footer: {
                    Text("The developer gives this address. AltStore and SideStore sources work.")
                }
                Section {
                    Explain(text: "Only add sources you trust.", symbol: "exclamationmark.shield")
                }
                Button {
                    let url = input
                    input = ""
                    adding = false
                    Task { await store.add(url) }
                } label: { Text("Add this source").font(.headline).frame(maxWidth: .infinity) }
                    .disabled(input.isEmpty)
            }
            .navigationTitle("Add a source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { adding = false } } }
        }.presentationDetents([.medium, .large])
    }
}
