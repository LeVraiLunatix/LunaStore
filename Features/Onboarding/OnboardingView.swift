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
                            Text(verbatim: "LunaStore").font(.largeTitle.bold()).foregroundStyle(.white)
                                .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                            Text("Your apps, outside the App Store")
                                .foregroundStyle(.white.opacity(0.85)).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity).padding(.horizontal, 20).padding(.vertical, 36)
                        .background(LinearGradient.night, in: .rect(cornerRadius: 32))
                        VStack(alignment: .leading, spacing: 20) {
                            feature("square.and.arrow.down", "Install", "From a source or an IPA file.")
                            feature("arrow.triangle.2.circlepath", "Stay up to date", "New versions install by themselves.")
                            feature("iphone", "No computer", "The PC is only used once.")
                        }.card()
                        Text("Included: Sona, Drivecord, Delta, Manic EMU and more.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }.padding(20)
                }
                .background(Color(uiColor: .systemGroupedBackground))
                .safeAreaInset(edge: .bottom) {
                    VStack(spacing: 10) {
                        Button { store.signer.enabled = true; setup = true } label: {
                            Text("Get started").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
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
