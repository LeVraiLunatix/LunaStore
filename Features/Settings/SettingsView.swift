import SwiftUI
import VisionKit
import AVFoundation

struct SettingsView: View {
    @Environment(Store.self) var store
    @AppStorage("appearance") var appearance = "system"
    @AppStorage("alerts") var alerts = false
    @AppStorage("autoRefresh") var autoRefresh = true
    @AppStorage("autoUpdate") var autoUpdate = true
    @AppStorage("onboarded") var onboarded = false
    @State private var checked = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink { PhoneSetup() } label: {
                        HStack(spacing: 14) {
                            Image(systemName: store.signer.ready ? "checkmark.seal.fill" : "person.crop.circle.badge.exclamationmark")
                                .font(.largeTitle).foregroundStyle(store.signer.ready ? Color.green : Color.orange)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Account and pairing").font(.headline)
                                Text(store.signer.ready ? LocalizedStringKey("Everything is ready") : LocalizedStringKey("To finish"))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 4)
                    }
                }
                Section {
                    Toggle("Updates", isOn: $autoUpdate)
                        .onChange(of: autoUpdate) { _, on in
                            store.schedule()
                            if on { Task { await store.maintain(background: false) } }
                        }
                    Toggle("Renewal", isOn: $autoRefresh)
                        .onChange(of: autoRefresh) { _, _ in store.schedule() }
                    Toggle("Notifications", isOn: Binding(get: { alerts }, set: { value in
                        Task { await store.notifications(value) }
                    }))
                } header: {
                    Text("Automatic")
                } footer: {
                    Text("When LunaStore opens, and in the background when iOS allows it. Wi-Fi is needed.")
                }
                Section {
                    Picker("Appearance", selection: $appearance) {
                        Text("System").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                }
                Section("Help") {
                    NavigationLink { HelpView() } label: { Label("How it works", systemImage: "questionmark.circle") }
                    Button("Welcome guide", systemImage: "sparkles") { store.showSettings = false; onboarded = false }.disabled(store.busy)
                    NavigationLink { AdvancedView() } label: { Label("Advanced", systemImage: "wrench.and.screwdriver") }
                }
                Section {
                    LabeledContent("Version", value: Store.version + " (" + Store.build + ")")
                    if let item = store.ownUpdate {
                        Button("Install version \(item.latest.version) (\(item.latest.build ?? ""))", systemImage: "arrow.down.circle.fill") {
                            Task { await store.prepare(item, quiet: true) }
                        }.disabled(store.busy)
                    } else {
                        Button("Check for updates", systemImage: "arrow.clockwise") {
                            Task { await store.sync(); await store.checkOwn(); checked = store.own != nil }
                        }
                        if checked { Text("LunaStore is up to date").foregroundStyle(.secondary) }
                    }
                } header: {
                    Text("LunaStore")
                } footer: {
                    Text("LunaStore closes: open it again.")
                }
            }
            .navigationTitle("Settings")
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar { Button("Done") { store.showSettings = false } }
            .contentMargins(.top, 8, for: .scrollContent)
            .operationBanner()
        }
    }
}

struct AdvancedView: View {
    @Environment(Store.self) var store
    @State private var logs: URL?
    @State private var cleaned = false

    var body: some View {
        Form {
            Section("Signing") {
                if !store.signer.enabled {
                    NavigationLink { PairingView() } label: { Label("Account and computer", systemImage: "desktopcomputer") }
                }
                NavigationLink {
                    List {
                        if !store.signer.enabled { AccountInfo() }
                        ForEach(store.apps) { app in
                            if let receipt = app.record?.receipt { Profiles(receipt: receipt) }
                        }
                        Link("Developer portal", destination: URL(string: "https://developer.apple.com/account/")!)
                    }.navigationTitle("Signing").navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label("Profiles & App IDs", systemImage: "checkmark.seal")
                }
                NavigationLink { List { VPNControls() }.navigationTitle("LocalDevVPN").navigationBarTitleDisplayMode(.inline) } label: {
                    Label("LocalDevVPN (backup)", systemImage: "network")
                }
            }
            Section {
                Button("Clear unused IPA files") {
                    Task { await store.prune(); cleaned = store.error == nil }
                }.disabled(store.busy)
                if cleaned { Text("Unused files cleared").foregroundStyle(.secondary) }
                Button("Prepare the log") {
                    do { logs = try store.export() } catch { store.report(error) }
                }
                if let logs { ShareLink(item: logs) { Label("Export log", systemImage: "square.and.arrow.up") } }
                NavigationLink("Licenses") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("LunaStore is free software under the AGPL 3.0 licence. It includes LiveContainer.")
                            Link("Source code", destination: URL(string: "https://github.com/LeVraiLunatix/LunaStore")!)
                            ForEach(["AGPL-3.0", "ZIPFoundation"], id: \.self) { name in
                                if let url = Bundle.main.url(forResource: name, withExtension: "txt"),
                                   let text = try? String(contentsOf: url, encoding: .utf8) {
                                    Text(verbatim: name).font(.headline)
                                    Text(verbatim: text).font(.footnote).textSelection(.enabled)
                                }
                            }
                        }.padding()
                    }.navigationTitle("Licenses")
                }
            }
        }.navigationTitle("Advanced").navigationBarTitleDisplayMode(.inline)
    }
}

struct HelpView: View {
    var body: some View {
        VStack(spacing: 14) {
            topic("Installing an app", "arrow.down.app",
                  "Tap Get, check the summary, then tap Install. LunaStore downloads the app, asks Apple for permission, signs it with your account and installs it. Keep the app open until it finishes.")
            topic("Why 7 days?", "calendar",
                  "Apple gives free accounts a signature that lasts 7 days. After that the app no longer opens. Renewing signs it again and keeps your data. LunaStore does it for you when it can.")
            topic("No VPN needed", "wifi",
                  "LunaStore talks to your iPhone directly, as a computer would. Keep Wi-Fi on, or Personal Hotspot: with neither, nothing can be installed.")
            topic("Automatic updates", "arrow.triangle.2.circlepath",
                  "LunaStore checks your sources and installs new versions when you open it, and in the background when iOS allows it. It needs Wi-Fi and a saved session. A new version that asks for more waits for your approval.")
            topic("Free account limits", "exclamationmark.circle",
                  "3 sideloaded apps at once, LunaStore included. 10 new App IDs per week, and each widget counts as one. One signing certificate, shared with the Windows window.")
            topic("Your IPA files", "doc.badge.plus",
                  "Use Install an IPA file, or share a file from the Files app to LunaStore. Apps bought from the App Store are encrypted and cannot be installed.")
            topic("Sources", "square.stack.3d.up",
                  "A source is a web address listing a developer’s apps. Add one in the Sources tab. Its apps appear in the store and get updates.")
            topic("When something fails", "lifepreserver",
                  "Turn Wi-Fi on and try once more. If it still fails, pair this iPhone again. If Apple says the account is locked or limited, stop: every new attempt makes the wait longer. Settings, Advanced, lets you export a log.")
        }
        .page()
        .navigationTitle("How it works")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func topic(_ title: LocalizedStringKey, _ symbol: String, _ text: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.headline).foregroundStyle(Color.lunar)
            Text(text).font(.callout)
        }.card()
    }
}

struct AccountInfo: View {
    @Environment(Store.self) var store
    var body: some View {
        Section("Apple Account") {
            Text("On Windows, sign in and complete two-factor verification in LunaStore Companion. On Mac, use Xcode. Never enter your Apple password here.")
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
    @State private var scanning = false
    @State private var scanError = false
    var body: some View {
        Section("Pair a computer") {
            Text("On Windows, open Apple Devices and connect this iPhone by USB. Trust the PC, enable Developer Mode and open LunaStore Companion. On the same Wi-Fi, scan your computer’s QR code or paste its private code.")
            SecureField("Private pairing code", text: $code).textInputAutocapitalization(.never).autocorrectionDisabled()
            if DataScannerViewController.isSupported {
                Button("Scan pairing QR code", systemImage: "qrcode.viewfinder") {
                    Task {
                        if await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable {
                            scanning = true
                        } else { scanError = true }
                    }
                }
                .disabled(store.checking || store.busy)
                .sheet(isPresented: $scanning) {
                    NavigationStack {
                        PairScanner { result in
                            scanning = false
                            if let result { code = result } else { scanError = true }
                        }
                        .navigationTitle("Scan pairing QR code")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Cancel") { scanning = false } }
                    }
                }
            }
            if scanError { Text("Scan unavailable. Paste your private code instead.").foregroundStyle(.secondary) }
            if let pair = try? Pairing(code) {
                Text(pair.base.absoluteString).font(.footnote.monospaced())
            }
            Button("Verify and save") {
                let input = code
                code = ""
                Task { await store.pair(input) }
            }.disabled(code.isEmpty || store.checking || store.busy)
            if let status = store.paired {
                Label("Connected", systemImage: "checkmark.shield.fill")
                LabeledContent("Device suffix", value: status.device)
            }
            Text("Your computer receives the IPA for inspection. You approve signing on this iPhone.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct PairScanner: UIViewControllerRepresentable {
    let finish: @MainActor (String?) -> Void

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var finish: (@MainActor (String?) -> Void)?

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in addedItems {
                guard case .barcode(let barcode) = item, let payload = barcode.payloadStringValue,
                      payload.hasPrefix("LUNA1|") else { continue }
                let value = String(payload.dropFirst(6))
                guard (try? Pairing(value)) != nil else { continue }
                dataScanner.stopScanning()
                finish?(value)
                finish = nil
                return
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.finish = finish
        return coordinator
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                recognizesMultipleItems: false)
        scanner.delegate = context.coordinator
        Task { @MainActor in
            do { try scanner.startScanning() } catch { finish(nil) }
        }
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }
}

struct PairingView: View {
    @Environment(Store.self) var store
    var body: some View {
        Form {
            AccountInfo()
            PairingControls()
            Button("Forget computer", role: .destructive) {
                do { try Keychain.clear(); store.paired = nil }
                catch { store.report(error) }
            }.disabled(store.busy || store.checking)
        }.navigationTitle("Apple Account & computer")
    }
}

struct VPNControls: View {
    @Environment(Store.self) var store
    var body: some View {
        let vpn = store.vpn
        Section {
            if vpn.available {
                Button("Turn on LocalDevVPN", systemImage: "power") { Task { await vpn.connect() } }
            } else {
                Text("LocalDevVPN is not installed on this iPhone.")
                Link("Get LocalDevVPN", destination: URL(string: "https://github.com/jkcoxson/LocalDevVPN")!)
            }
            Button("Test the connection", systemImage: "dot.radiowaves.left.and.right") { Task { await vpn.probe() } }
                .disabled(vpn.testing)
            if vpn.testing { ProgressView() }
            if !vpn.result.isEmpty { Text(vpn.result).font(.footnote) }
        } header: {
            Text("LocalDevVPN")
        } footer: {
            Text("Only useful if the direct connection fails and you still have this app: Apple removed it from the App Store.")
        }.onAppear { vpn.detect() }
    }
}
