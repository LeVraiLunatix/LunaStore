import SwiftUI
import UniformTypeIdentifiers

struct PhoneSetup: View {
    @Environment(Store.self) private var store
    @State private var importing = false
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var consent = false
    @State private var remember = true
    @State private var issue: String?
    @State private var failed = false
    @State private var received = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var signer = store.signer
        Form {
            if signer.enabled {
                Section {
                    HStack(spacing: 16) {
                        Image(systemName: signer.ready ? "checkmark.seal.fill" : "moon.stars.fill")
                            .font(.largeTitle).foregroundStyle(signer.ready ? Color.green : Color.lunar)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(signer.ready ? LocalizedStringKey("Everything is ready") : LocalizedStringKey("Two steps"))
                                .font(.title3.bold())
                            Text(signer.ready ? LocalizedStringKey("No computer needed.") : LocalizedStringKey("Only once."))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 6)
                }
                if let message = issue ?? signer.resumeIssue {
                    Section {
                        Label { Text(verbatim: message) } icon: { Image(systemName: "exclamationmark.triangle") }
                            .foregroundStyle(.orange).font(.footnote)
                    }
                }
                account
                if signer.prompt.isEmpty {
                    pairing
                    if !signer.teams.isEmpty { certificates }
                }
            }
            if signer.prompt.isEmpty {
                Section {
                    Toggle("Sign on iPhone", isOn: $signer.enabled)
                    if !signer.enabled { NavigationLink("Apple Account & computer") { PairingView() } }
                } footer: {
                    Text("Turn off to go through a computer.")
                }
            }
        }
        .disabled(store.busy || signer.working)
        // Feedback must show wherever the form is scrolled.
        .overlay { if signer.working { ProgressView().controlSize(.large).padding(28).glassEffect() } }
        .alert("LunaStore", isPresented: $failed) { Button("OK") {} } message: { Text(verbatim: issue ?? "") }
        .navigationTitle("Account and pairing")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            detect()
            await signer.resume()
        }
        .onChange(of: phase) { _, value in if value == .active { detect() } }
        .onDisappear { password = ""; code = "" }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): verify(url)
            case .failure(let error): issue = error.localizedDescription; failed = true
            }
        }
    }

    @ViewBuilder private var account: some View {
        @Bindable var signer = store.signer
        Section {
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
            } else if !signer.teams.isEmpty {
                Label("Signed in", systemImage: "person.crop.circle.badge.checkmark")
                    .foregroundStyle(Color.lunar)
                Picker("Team", selection: $signer.team) {
                    ForEach(signer.teams) { team in
                        Text(verbatim: (team.name ?? "") + " · " + team.id).tag(team.id)
                    }
                }
                Button("Sign out", role: .destructive) {
                    perform { try await signer.signOut(); email = ""; consent = false; remember = false }
                }
            } else {
                if signer.remembered {
                    Button("Restore session") { perform { await signer.resume(force: true) } }
                    Button("Sign out", role: .destructive) { perform { try await signer.signOut() } }
                }
                TextField("Apple Account", text: $email).keyboardType(.emailAddress).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().textContentType(.username)
                SecureField("Password", text: $password).textContentType(.password)
                Toggle(isOn: $consent) {
                    Text("Allow Anisette")
                    Text(verbatim: "mac-ani.jkcoxson.com")
                }
                Toggle("Stay signed in", isOn: $remember)
                Button {
                    let request: [String: Any] = ["op":"login", "email":email.trimmingCharacters(in: .whitespacesAndNewlines),
                                                  "password":password, "consent":consent, "remember":remember]
                    password = ""
                    answer(request)
                } label: {
                    Text("Sign in").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 5)
                }
                .buttonStyle(.glassProminent).disabled(!consent || email.isEmpty || password.isEmpty)
            }
        } header: {
            step("1 · Apple Account", done: !signer.teams.isEmpty)
        } footer: {
            Text("A free account is enough. Your password is never saved. Anisette is technical data Apple asks for, prepared by that server.")
        }
    }

    private func step(_ title: LocalizedStringKey, done: Bool) -> some View {
        HStack {
            Text(title)
            if done { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green) }
        }
    }

    @ViewBuilder private var pairing: some View {
        @Bindable var signer = store.signer
        Section {
            if !signer.device.isEmpty {
                Label("Connected", systemImage: "checkmark.shield.fill")
                LabeledContent("Device suffix", value: String(signer.device.suffix(6)))
            }
            if !signer.hasKeys || !signer.direct {
                Label("Plug this iPhone into your PC", systemImage: "1.circle")
                Label("Create the code below", systemImage: "2.circle")
                Label("Type it in the Windows window", systemImage: "3.circle")
                if !signer.usbCode.isEmpty {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        if context.date < signer.usbDeadline {
                            VStack(spacing: 6) {
                                Text(verbatim: String(signer.usbCode.prefix(4)) + "  " + String(signer.usbCode.suffix(4)))
                                    .font(.largeTitle.bold().monospacedDigit()).foregroundStyle(Color.lunar).privacySensitive()
                                Text(signer.usbDeadline, style: .timer).font(.caption.monospacedDigit())
                            }.frame(maxWidth: .infinity)
                        } else { Text("Code expired") }
                    }
                }
                Button("Create the code", systemImage: "cable.connector") { perform { try signer.beginUSB() } }
            }
            if received || !signer.hasKeys || !signer.direct {
                Button("Verify pairing", systemImage: "checkmark.shield") { verify(signer.received) }
            }
            if signer.hasKeys { Button("Test the connection", systemImage: "wifi") { verify(nil) } }
            DisclosureGroup("Advanced options") {
                LabeledContent("RemotePairing port") {
                    TextField("49152", text: $signer.port).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        .onChange(of: signer.port) { signer.device = "" }
                }
                Button("Import a file", systemImage: "doc.badge.plus") { importing = true }
                if signer.hasKeys {
                    Button("Forget pairing", role: .destructive) { perform { try await signer.forget() } }
                }
            }
        } header: { step("2 · Pair this iPhone", done: !signer.device.isEmpty) }
          footer: { Text("Once, with the PC. Keep Wi-Fi on: no VPN is needed.") }
    }

    @ViewBuilder private var certificates: some View {
        let signer = store.signer
        Section {
            Button("Show certificates", systemImage: "checkmark.seal") {
                perform { try await signer.inspectCertificates() }
            }
            if let report = signer.certificates {
                if report.entries.isEmpty { Text("No development certificates found.") }
                ForEach(Array(report.entries.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: row.machine?.isEmpty == false ? row.machine! : "Apple Development").bold()
                        if row.active == nil { Text("Unavailable") }
                        else if row.active != true { Text("Inactive") }
                        else if row.matching == true { Text("Key available on this iPhone") }
                        else { Text("Different signing key") }
                        if let expiry = row.expiry { Text(Date(timeIntervalSince1970: expiry), style: .date) }
                    }.font(.subheadline)
                }
            }
        } header: { Text("Certificates") }
          footer: { Text("Read only: nothing is changed.") }
    }

    private func detect() {
        received = FileManager.default.fileExists(atPath: store.signer.received.path)
    }
    private func verify(_ input: URL?) { perform { try await store.signer.verify(input); detect() } }
    private func answer(_ input: [String: Any]) { perform { try await store.signer.login(input) } }
    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        issue = nil
        store.signer.resumeIssue = nil
        Task { do { try await action() } catch { issue = Store.message(error); failed = true } }
    }
}
