import SwiftUI

struct OnboardingView: View {
    @Environment(Store.self) var store
    @AppStorage("onboarded") var onboarded = false
    @AppStorage("alerts") var alerts = false
    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    let symbols = ["moon.stars.fill", "square.stack.3d.up", "person.crop.circle", "network",
                   "desktopcomputer", "checkmark.shield", "bell", "sparkles"]
    let titles: [LocalizedStringKey] = ["Welcome to LunaStore", "Your apps, in one place", "Apple Account",
                                       "Optional VPN", "Pair Mac", "Check prerequisites", "Expiration alerts", "Explore LunaStore"]
    var body: some View {
        NavigationStack {
            VStack {
                ProgressView(value: Double(page + 1), total: 8).padding(.horizontal, 24)
                List {
                    VStack(alignment: .leading, spacing: 22) {
                        Image(systemName: symbols[page]).font(.system(size: 50, weight: .medium))
                            .foregroundStyle(Color.lunar).accessibilityHidden(true)
                        Text(titles[page]).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    }.listRowBackground(Color.clear)
                    switch page {
                    case 0:
                        Text("Discover independent apps and manage their signatures from your iPhone.")
                    case 1:
                        Text("Add trusted catalogs or import an IPA. Review permissions before your personal Mac signs and installs the app.")
                        Text("Free accounts have short-lived profiles and limited App IDs. Keep backups before reinstalling.")
                    case 2:
                        Text("On your Mac, sign in under Xcode › Settings › Accounts. Complete two-factor verification there and choose your team. Never paste an Apple password here.")
                    case 3: VPNControls()
                    case 4: PairingControls()
                    case 5: AccountInfo()
                    case 6:
                        Text("Get a reminder one day before a tracked signature expires. Background refresh is optional.")
                        if alerts { Label("Alerts enabled", systemImage: "checkmark.circle") }
                        else { Button("Enable alerts") { Task { await store.notifications(true) } } }
                    default:
                        Text("Discover starts with Sona and Drivecord. Your iPhone will contact their public repositories. Manage them in Sources.")
                        if store.paired == nil { Text("Browse now and pair a Mac in Settings before installing.") }
                    }
                }.scrollContentBackground(.hidden).id(page)
                Button {
                    if page == 7 { onboarded = true }
                    else { withAnimation(reduceMotion ? nil : .snappy) { page += 1 } }
                } label: {
                    Text(page == 7 ? LocalizedStringKey("Open LunaStore") : LocalizedStringKey("Continue"))
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                .buttonStyle(.glassProminent).padding(.horizontal, 24).padding(.bottom)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .toolbar {
                if page > 0 {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back", systemImage: "chevron.left") { page -= 1 }
                    }
                }
                if page < 7 { Button("Skip setup") { page = 7 } }
            }
        }
    }
}
