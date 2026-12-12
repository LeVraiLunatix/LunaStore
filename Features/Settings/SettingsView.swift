import SwiftUI

struct SettingsView: View {
    @Environment(Store.self) var store
    @AppStorage("appearance") var appearance = "system"
    @AppStorage("alerts") var alerts = false
    @AppStorage("autoRefresh") var autoRefresh = false
    @AppStorage("onboarded") var onboarded = false
    @State private var logs: URL?
    @State private var cleaned = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Signing") {
                    NavigationLink { PairingView() } label: { Label("Apple Account & Mac", systemImage: "desktopcomputer") }
                    NavigationLink {
                        List {
                            AccountInfo()
                            ForEach(store.apps) { app in
                                if let receipt = app.record?.receipt { Profiles(receipt: receipt) }
                            }
                            Link("Developer portal", destination: URL(string: "https://developer.apple.com/account/")!)
                        }.navigationTitle("Signing")
                    } label: {
                        Label("Certificates, profiles & App IDs", systemImage: "checkmark.seal")
                    }
                    NavigationLink { List { VPNControls() }.navigationTitle("LocalDevVPN") } label: {
                        Label("LocalDevVPN", systemImage: "network")
                    }
                }
                Section {
                    Toggle("Automatic refresh", isOn: $autoRefresh)
                        .onChange(of: autoRefresh) { _, _ in store.schedule() }
                    Toggle("Expiration alerts", isOn: Binding(get: { alerts }, set: { value in
                        Task { await store.notifications(value) }
                    }))
                } footer: {
                    Text("iOS chooses when to run. Keep your paired Mac awake and on the same network.")
                }
                Section {
                    Picker("Appearance", selection: $appearance) {
                        Text("System").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                    Button("Clear unused IPA files") {
                        Task { await store.prune(); cleaned = store.error == nil }
                    }.disabled(store.busy)
                    if cleaned { Text("Unused files cleared").foregroundStyle(.secondary) }
                    Button("Prepare redacted log") {
                        do { logs = try store.export() } catch { store.report(error) }
                    }
                    if let logs { ShareLink(item: logs) { Label("Export log", systemImage: "square.and.arrow.up") } }
                }
                Section("About") {
                    LabeledContent("LunaStore", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    Button("Setup guide") { onboarded = false }.disabled(store.busy)
                    NavigationLink("Open source licenses") {
                        ScrollView {
                            if let url = Bundle.main.url(forResource: "ZIPFoundation", withExtension: "txt"),
                               let text = try? String(contentsOf: url, encoding: .utf8) {
                                Text(verbatim: text).font(.footnote).padding().textSelection(.enabled)
                            }
                        }.navigationTitle("ZIPFoundation")
                    }
                }
            }.navigationTitle("Settings")
        }
    }
}

struct AccountInfo: View {
    @Environment(Store.self) var store
    var body: some View {
        Section("Apple Account") {
            Text("On your Mac, sign in under Xcode › Settings › Accounts. Complete two-factor verification there and choose your team. Never paste an Apple password here.")
            if let status = store.paired {
                LabeledContent("Team", value: status.team)
                LabeledContent("Device suffix", value: status.device)
                LabeledContent("App ID prefix", value: status.namespace)
                Text("Development certificates").bold()
                Tags(values: status.certificates)
            }
            Button("Check connection") { Task { await store.pair() } }.disabled(store.checking)
            if store.checking { ProgressView() }
        }
    }
}

struct PairingControls: View {
    @Environment(Store.self) var store
    @State private var code = ""
    var body: some View {
        Section("Pair Mac") {
            Text("Connect this iPhone by USB, trust the Mac and enable Developer Mode. Start Companion/server.py on your Mac as described in the README. Copy its private code.")
            SecureField("Private pairing code", text: $code).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Verify and save") {
                let input = code
                code = ""
                Task { await store.pair(input) }
            }.disabled(code.isEmpty || store.checking || store.busy)
            Text("Your Mac receives the IPA for inspection. You approve signing after reviewing permissions on this iPhone.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct PairingView: View {
    @Environment(Store.self) var store
    var body: some View {
        Form {
            AccountInfo()
            PairingControls()
            Button("Forget Mac", role: .destructive) {
                do { try Keychain.clear(); store.paired = nil }
                catch { store.report(error) }
            }.disabled(store.busy || store.checking)
        }.navigationTitle("Apple Account & Mac")
    }
}

struct VPNControls: View {
    @Environment(Store.self) var store
    var body: some View {
        let vpn = store.vpn
        Section("LocalDevVPN") {
            Text("Optional for diagnostics. The Mac handles pairing and installation. This test checks a TCP port only.")
            if vpn.available {
                Button("Request VPN connection") { Task { await vpn.connect() } }
            } else {
                Text("LocalDevVPN unavailable")
                Link("LocalDevVPN · GitHub", destination: URL(string: "https://github.com/jkcoxson/LocalDevVPN")!)
            }
            Button("Test 10.7.0.1:49152") { Task { await vpn.probe() } }.disabled(vpn.testing)
            if vpn.testing { ProgressView() }
            if !vpn.result.isEmpty { Text(vpn.result).font(.footnote) }
        }.onAppear { vpn.detect() }
    }
}
