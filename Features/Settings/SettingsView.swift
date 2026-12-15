import SwiftUI
import VisionKit
import AVFoundation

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
                    NavigationLink { PhoneSetup() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle.fill").font(.largeTitle).foregroundStyle(Color.lunar)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Apple Account").font(.headline)
                                if store.signer.teams.isEmpty { Text("Sign in on iPhone").font(.subheadline) }
                                else { Text(verbatim: store.signer.team).font(.subheadline).foregroundStyle(.secondary) }
                            }
                        }.padding(.vertical, 5)
                    }
                    if !store.signer.enabled {
                        NavigationLink { PairingView() } label: { Label("Apple Account & computer", systemImage: "desktopcomputer") }
                    }
                    NavigationLink {
                        List {
                            if store.signer.enabled {
                                NavigationLink("Check development certificates") { PhoneSetup() }
                            } else { AccountInfo() }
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
                    if store.signer.enabled {
                        Text("iOS decides when to run. A valid Apple session, Wi-Fi and LocalDevVPN are required.")
                    } else { Text("iOS chooses when to run. Keep your computer awake and connected to this iPhone.") }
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
        Section("LocalDevVPN") {
            Text("Required for signing on iPhone. The TCP test alone does not confirm pairing.")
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
