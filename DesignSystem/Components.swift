import SwiftUI
import UniformTypeIdentifiers

extension Color {
    static var lunar: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
              ? UIColor(red: 0.56, green: 0.44, blue: 0.93, alpha: 1)  // white button text stays readable
              : UIColor(red: 0.38, green: 0.21, blue: 0.78, alpha: 1)
        })
    }
}

extension LinearGradient {
    static var night: LinearGradient {
        LinearGradient(colors: [Color(red: 0.36, green: 0.22, blue: 0.78), Color(red: 0.11, green: 0.09, blue: 0.27)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct Errors: ViewModifier {
    @Environment(Store.self) var store
    let enabled: Bool
    func body(content: Content) -> some View {
        content.alert("Something went wrong", isPresented: Binding(get: { enabled && store.error != nil },
            set: { if !$0 { store.error = nil } })) {
                Button("OK") { store.error = nil }
            } message: { Text(store.error ?? "") }
    }
}

private struct IPAImporter: ViewModifier {
    @Environment(Store.self) var store
    @Binding var shown: Bool
    func body(content: Content) -> some View {
        content.fileImporter(isPresented: $shown, allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data]) { result in
            switch result {
            case .success(let url): Task { await store.prepare(input: url) }
            case .failure(let error): store.report(error)
            }
        }
    }
}

extension View {
    func storeErrors(enabled: Bool = true) -> some View { modifier(Errors(enabled: enabled)) }
    func ipaImporter(_ shown: Binding<Bool>) -> some View { modifier(IPAImporter(shown: shown)) }
    func operationBanner() -> some View { safeAreaInset(edge: .bottom) { OperationBanner() } }

    func card() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 24))
    }

    /// The plain white page of the store's shelves and product sheets.
    func shelfPage() -> some View {
        ScrollView { self.padding(.horizontal, 20).padding(.vertical, 10) }
            .background(Color(uiColor: .systemBackground))
    }

    /// The scrolling page every main screen is built on.
    func page() -> some View {
        ScrollView { self.padding(.horizontal, 18).padding(.vertical, 10) }
            .background(Color(uiColor: .systemGroupedBackground))
    }
}

struct SectionTitle: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }
}

/// A short explanation, always next to what it explains.
struct Explain: View {
    let text: LocalizedStringKey
    var symbol = "info.circle"
    var body: some View {
        Label { Text(text) } icon: { Image(systemName: symbol).foregroundStyle(Color.lunar) }
            .font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Icon: View {
    let url: URL?
    var size: CGFloat = 56
    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                Color.lunar.opacity(0.12)
                Image(systemName: "moon.stars.fill").foregroundStyle(Color.lunar).font(size > 70 ? .largeTitle : .title2)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.235, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Plain words for each step of an installation.
func stepTitle(_ stage: String) -> LocalizedStringKey {
    switch stage {
    case "download": "Downloading the app"
    case "audit": "Checking the file"
    case "upload": "Sending to your computer"
    case "queued": "Waiting"
    case "review": "Waiting for your approval"
    case "provision": "Asking Apple for permission"
    case "sign": "Signing with your certificate"
    case "package": "Rebuilding the file"
    case "install": "Installing on your iPhone"
    case "cancelled": "Cancelling"
    default: "Working"
    }
}

/// Floats above the tab bar while something installs, wherever the user is.
struct OperationBanner: View {
    @Environment(Store.self) var store
    var body: some View {
        if let event = store.active, store.review == nil {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.label).font(.subheadline.bold()).lineLimit(1)
                        Text(stepTitle(store.stage)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                if let fraction = store.fraction {
                    ProgressView(value: fraction).accessibilityValue(Text(fraction, format: .percent))
                }
                Text("Keep LunaStore open.").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(14)
            .glassEffect(in: .rect(cornerRadius: 22))
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
        }
    }
}

struct InstallButton: View {
    @Environment(Store.self) var store
    let item: Listing
    var body: some View {
        let app = store.apps.first { $0.bundle == item.bundle }
        let newer = app.flatMap { store.update($0) }?.id == item.id
        if store.active?.label == item.name {
            // A ring that fills while downloading, then spins while Apple and iOS work.
            Group {
                if let fraction = store.fraction, fraction < 1 {
                    Circle().trim(from: 0, to: max(0.04, fraction))
                        .stroke(style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90)).frame(width: 24, height: 24)
                        .accessibilityValue(Text(fraction, format: .percent))
                } else { ProgressView() }
            }.frame(minWidth: 72, minHeight: 32)
        } else {
            Button { Task { await store.prepare(item, quiet: newer) } } label: {
                Text(app == nil ? "Get" : (newer ? "Update" : "Reinstall"))
                    .font(.subheadline.bold()).lineLimit(1).frame(minWidth: 52)
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule).disabled(store.busy)
        }
    }
}

struct ListingRow: View {
    let item: Listing
    @Environment(\.dynamicTypeSize) var size
    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 14))
        layout {
            NavigationLink {
                ListingDetail(item: item)
            } label: {
                HStack(spacing: 14) {
                    Icon(url: item.icon, size: 62)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).font(.body).lineLimit(1)
                        Text(item.subtitle ?? (item.summary.isEmpty ? item.developer : item.summary))
                            .font(.footnote).foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(0.85)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain).navigationLinkIndicatorVisibility(.hidden)
            InstallButton(item: item)
        }
        .padding(.vertical, 8)
    }
}

struct UpdatesCard: View {
    @Environment(Store.self) var store
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("\(store.updates.count) updates available", systemImage: "arrow.down.circle.fill")
                .font(.headline).foregroundStyle(Color.lunar)
            ForEach(store.updates) { item in
                HStack(spacing: 12) {
                    Icon(url: item.icon, size: 40)
                    VStack(alignment: .leading) {
                        Text(item.name).font(.subheadline.bold())
                        Text(item.latest.version).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    InstallButton(item: item)
                }
            }
            if store.updates.count > 1 {
                Button { Task { await store.updateAll() } } label: { Text("Update all").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent).disabled(store.busy)
            }
        }.card()
    }
}

struct SelfUpdateCard: View {
    @Environment(Store.self) var store
    let item: Listing
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("New LunaStore version", systemImage: "sparkles").font(.headline).foregroundStyle(Color.lunar)
            Text("Version \(item.latest.version) (\(item.latest.build ?? ""))").font(.subheadline.bold())
            if let notes = item.latest.notes { Text(notes).font(.footnote).foregroundStyle(.secondary).lineLimit(5) }
            Button { Task { await store.prepare(item, quiet: true) } } label: {
                Text("Update LunaStore").frame(maxWidth: .infinity)
            }.buttonStyle(.glassProminent).disabled(store.busy)
            Explain(text: "LunaStore closes: open it again.")
        }.card()
    }
}

struct ImportCard: View {
    @Environment(Store.self) var store
    let choose: () -> Void
    var body: some View {
        Button(action: choose) {
            HStack(spacing: 14) {
                Image(systemName: "doc.badge.plus").font(.title2).foregroundStyle(Color.lunar)
                    .frame(width: 48, height: 48).background(Color.lunar.opacity(0.12), in: .rect(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Install an IPA file").font(.headline)
                    Text("From Files or iCloud Drive")
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }.card().contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(store.busy)
    }
}

struct Tags: View {
    let values: [String]
    var body: some View {
        ForEach(Array(values.enumerated()), id: \.offset) { _, text in
            Text(verbatim: text).font(.callout).textSelection(.enabled)
        }
    }
}
