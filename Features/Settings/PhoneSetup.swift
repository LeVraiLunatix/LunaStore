import SwiftUI
import UniformTypeIdentifiers

struct PhoneSetup: View {
    @Environment(Store.self) private var store
    @State private var importing = false
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var consent = false
    @State private var issue: String?
    @State private var received = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var signer = store.signer
        Form {
            Section {
                Toggle("Sign on iPhone", isOn: $signer.enabled)
                    .disabled(!signer.prompt.isEmpty)
            } footer: {
                Text("Turn off to use a paired computer. The app never switches automatically.")
            }
            if signer.enabled {
                VPNControls()
                Section {
                    LabeledContent("RemotePairing port") {
                        TextField("49152", text: $signer.port).keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .onChange(of: signer.port) { signer.device = "" }
                    }
                    if received || !signer.hasKeys {
                        Button("Use pairing from USB", systemImage: "cable.connector") { verify(signer.received) }
                    }
                    Button("Import pairing file", systemImage: "doc.badge.plus") { importing = true }
                    if signer.hasKeys { Button("Check pairing") { verify(nil) } }
                    if !signer.device.isEmpty {
                        Label("Connected", systemImage: "checkmark.shield.fill")
                        LabeledContent("Device suffix", value: String(signer.device.suffix(6)))
                    }
                } header: { Text("Private pairing") }
                  footer: {
                    Text("On Windows, choose Prepare iPhone. You can also import your own RemotePairing file. Never share it.")
                }.disabled(!signer.prompt.isEmpty)
                if !signer.device.isEmpty { account }
                if signer.working { ProgressView() }
                if let issue { Text(verbatim: issue).foregroundStyle(.red) }
                if signer.hasKeys && signer.prompt.isEmpty {
                    Button("Forget iPhone pairing", role: .destructive) {
                        perform { try await signer.forget() }
                    }
                }
            } else {
                NavigationLink("Apple Account & computer") { PairingView() }
            }
        }
        .disabled(store.busy || signer.working)
        .navigationTitle("Sign on iPhone")
        .onAppear { detect() }
        .onChange(of: phase) { _, value in if value == .active { detect() } }
        .onDisappear { password = ""; code = "" }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): verify(url)
            case .failure(let error): issue = error.localizedDescription
            }
        }
    }

    @ViewBuilder private var account: some View {
        @Bindable var signer = store.signer
        Section("Apple Account") {
            if !signer.prompt.isEmpty {
                if signer.prompt == "method" {
                    Button("Send to trusted devices") { answer(["method":"devices"]) }
                } else {
                    SecureField("Verification code", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                    Button("Verify code") { answer(["code":code]); code = "" }.disabled(code.count != 6)
                }
                ForEach(signer.numbers) { number in
                    Button("SMS · ••\(number.suffix ?? "")") { answer(["sms":number.id]) }
                }
                Button("Cancel", role: .cancel) { answer([:]) }
            } else {
                if !signer.teams.isEmpty {
                    Picker("Team", selection: $signer.team) {
                        ForEach(signer.teams) { team in
                            Text(verbatim: (team.name ?? "") + " · " + team.id).tag(team.id)
                        }
                    }
                    if signer.ready { Label("Ready to sign", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                }
                TextField("Apple Account", text: $email).keyboardType(.emailAddress).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().textContentType(.username)
                SecureField("Password", text: $password).textContentType(.password)
                Text("Independent Apple sign-in via isideload. The password is not saved. After restarting LunaStore, sign in again.")
                    .font(.footnote)
                Toggle("Allow technical Anisette data to be sent to ani.iloader.app", isOn: $consent)
                    .font(.footnote)
                Button("Sign in on iPhone") {
                    let request: [String: Any] = ["op":"login", "email":email.trimmingCharacters(in: .whitespacesAndNewlines),
                                                  "password":password, "consent":consent]
                    password = ""
                    answer(request)
                }.disabled(!consent || email.isEmpty || password.isEmpty)
            }
        }
    }

    private func detect() {
        received = FileManager.default.fileExists(atPath: store.signer.received.path)
    }
    private func verify(_ input: URL?) { perform { try await store.signer.verify(input); detect() } }
    private func answer(_ input: [String: Any]) { perform { try await store.signer.login(input) } }
    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        issue = nil
        Task { do { try await action() } catch { issue = Store.message(error) } }
    }
}
