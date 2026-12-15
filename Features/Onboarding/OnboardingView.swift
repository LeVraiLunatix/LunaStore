import SwiftUI

struct OnboardingView: View {
    @Environment(Store.self) var store
    @AppStorage("onboarded") var onboarded = false
    @State private var setup = false

    var body: some View {
        NavigationStack {
            if setup {
                PhoneSetup()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(store.signer.ready ? LocalizedStringKey("Open LunaStore") : LocalizedStringKey("Later")) { onboarded = true }
                                .disabled(store.signer.working || !store.signer.prompt.isEmpty)
                        }
                    }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Image(systemName: "moon.stars.fill").font(.system(size: 62, weight: .medium))
                            .foregroundStyle(Color.lunar).accessibilityHidden(true).padding(.top, 28)
                        Text("Welcome to LunaStore").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        Text("Discover independent apps and manage their signatures from your iPhone.")
                            .foregroundStyle(.secondary)
                        Label("Sign in on iPhone", systemImage: "person.crop.circle")
                        Label("Pair once by USB", systemImage: "cable.connector")
                        Label("Install and renew over Wi-Fi with LocalDevVPN", systemImage: "wifi")
                        Text("Discover starts with Sona and Drivecord. Your iPhone will contact their public repositories. Manage them in Sources.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }.padding(.horizontal, 26)
                }
                VStack(spacing: 12) {
                    Button { store.signer.enabled = true; setup = true } label: {
                        Text("Set up LunaStore").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
                    }.buttonStyle(.glassProminent)
                    Button("Explore without signing in") { onboarded = true }
                }.padding(.horizontal, 24).padding(.bottom)
            }
        }
    }
}
