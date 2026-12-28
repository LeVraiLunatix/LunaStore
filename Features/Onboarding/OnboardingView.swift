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
                            Button(store.signer.ready ? LocalizedStringKey("Done") : LocalizedStringKey("Later")) { onboarded = true }
                                .disabled(store.signer.working || !store.signer.prompt.isEmpty)
                        }
                    }
            } else {
                ScrollView {
                    VStack(spacing: 24) {
                        VStack(spacing: 14) {
                            Image(systemName: "moon.stars.fill").font(.system(size: 54, weight: .medium))
                                .foregroundStyle(.white).accessibilityHidden(true)
                            Text("Welcome to LunaStore").font(.largeTitle.bold()).foregroundStyle(.white)
                                .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                            Text("Your apps outside the App Store, installed from your iPhone.")
                                .foregroundStyle(.white.opacity(0.85)).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity).padding(.horizontal, 20).padding(.vertical, 36)
                        .background(LinearGradient.night, in: .rect(cornerRadius: 32))
                        VStack(alignment: .leading, spacing: 20) {
                            feature("square.and.arrow.down", "Install", "Apps from your sources, or your own IPA files.")
                            feature("arrow.triangle.2.circlepath", "Stay up to date", "New versions and signatures are handled for you.")
                            feature("iphone", "On your own", "A computer is only needed the first time.")
                        }.card()
                        Text("LunaStore starts with the Sona and Drivecord sources. Your iPhone contacts their public repositories.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }.padding(20)
                }
                .background(Color(uiColor: .systemGroupedBackground))
                .safeAreaInset(edge: .bottom) {
                    VStack(spacing: 10) {
                        Button { store.signer.enabled = true; setup = true } label: {
                            Text("Start setup").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
                        }.buttonStyle(.glassProminent)
                        Button("Look around first") { onboarded = true }.font(.subheadline)
                    }.padding(.horizontal, 24).padding(.bottom, 8)
                }
            }
        }
    }

    private func feature(_ symbol: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Color.lunar).frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}
