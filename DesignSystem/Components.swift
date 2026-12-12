import SwiftUI

extension Color {
    static var lunar: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
              ? UIColor(red: 0.76, green: 0.68, blue: 1, alpha: 1)
              : UIColor(red: 0.38, green: 0.21, blue: 0.78, alpha: 1)
        })
    }
}

private struct Errors: ViewModifier {
    @Environment(Store.self) var store
    let enabled: Bool
    func body(content: Content) -> some View {
        content.alert("LunaStore", isPresented: Binding(get: { enabled && store.error != nil },
            set: { if !$0 { store.error = nil } })) {
                Button("OK") { store.error = nil }
            } message: { Text(store.error ?? "") }
    }
}

extension View {
    func storeErrors(enabled: Bool = true) -> some View { modifier(Errors(enabled: enabled)) }
}

struct Icon: View {
    let url: URL?
    var size: CGFloat = 56
    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                Color.lunar.opacity(0.10)
                Image(systemName: "moon.stars.fill").foregroundStyle(Color.lunar).font(.title2)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.235, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct OperationProgress: View {
    @Environment(Store.self) var store
    var body: some View {
        if store.active != nil {
            VStack(alignment: .leading, spacing: 8) {
                Text(LocalizedStringKey(store.stage)).font(.caption.bold())
                if let fraction = store.fraction {
                    ProgressView(value: fraction)
                        .accessibilityValue(Text(fraction, format: .percent))
                } else { ProgressView() }
            }
        }
    }
}

struct InstallButton: View {
    @Environment(Store.self) var store
    let item: Listing
    var body: some View {
        let app = store.apps.first { $0.bundle == item.bundle }
        let title: LocalizedStringKey = app == nil ? "Get" : (app.flatMap { store.update($0) }?.id == item.id ? "Update" : "Reinstall")
        if store.active?.label == item.name {
            OperationProgress().frame(maxWidth: 140)
        } else {
            Button(title) { Task { await store.prepare(item) } }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .font(.subheadline.bold()).disabled(store.busy)
                .accessibilityHint("Review the IPA with your paired computer before installation.")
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
                    Icon(url: item.icon)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.headline)
                        Text(item.developer).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
            InstallButton(item: item)
        }
        .padding(.vertical, 7)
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
