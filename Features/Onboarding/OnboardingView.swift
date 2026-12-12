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
                                       "LocalDevVPN", "Sign on iPhone", "Check prerequisites", "Expiration alerts", "Explore LunaStore"]
    var body: some View {
        NavigationStack {
            VStack {
                ProgressView(value: Double(page + 1), total: 8).padding(.horizontal, 24)
                List {
                    header
                    pageContent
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
                if page < 7 {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Skip setup") { page = 7 }
                    }
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 22) {
            Image(systemName: symbols[page]).font(.system(size: 50, weight: .medium))
                .foregroundStyle(Color.lunar).accessibilityHidden(true)
            Text(titles[page]).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
        }.listRowBackground(Color.clear)
    }

    @ViewBuilder private var pageContent: some View {
        switch page {
        case 0:
            Text("Discover independent apps and manage their signatures from your iPhone.")
        case 1:
            Text("Add trusted catalogs or import an IPA. Review permissions before installation.")
            Text("Free accounts have short-lived profiles and limited App IDs. Keep backups before reinstalling.")
        case 2:
            Text("Use the PC once to install LunaStore and transfer the private pairing file. Then sign in on this iPhone to sign and renew apps.")
        case 3: VPNControls()
        case 4: NavigationLink("Sign on iPhone") { PhoneSetup() }
        case 5:
            if store.signer.enabled {
                NavigationLink("Sign on iPhone") { PhoneSetup() }
                Text("Keep Wi-Fi and LocalDevVPN connected. No computer needed.")
            } else { PairingControls() }
        case 6:
            Text("Get a reminder one day before a tracked signature expires. Background refresh is optional.")
            if alerts { Label("Alerts enabled", systemImage: "checkmark.circle") }
            else { Button("Enable alerts") { Task { await store.notifications(true) } } }
        default:
            Text("Discover starts with Sona and Drivecord. Your iPhone will contact their public repositories. Manage them in Sources.")
            if !store.signer.ready && store.paired == nil { Text("Set up signing in Settings before installing.") }
        }
    }
}
