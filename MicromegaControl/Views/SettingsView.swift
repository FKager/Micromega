import SwiftUI

struct SettingsView: View {
    @ObservedObject var vm: DeviceViewModel
    let onDisconnect: () -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("autoConnect") private var autoConnect = true
    @AppStorage(MusicServerSetting.key) private var serverAddress = ""
    @State private var serverStatus: String?
    @AppStorage(HarmonySetting.hostKey) private var harmonyHost = ""
    @State private var typedHub = ""
    @State private var isSearchingHub = false
    @State private var hubMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                deviceSection
                musicServerSection
                harmonySection
                appSection
                disconnectSection
            }
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.tint(.white)
                }
            }
            .task(id: serverAddress) { await checkServer() }
        }
    }

    // MARK: - Sections

    private var deviceSection: some View {
        Section("Amplifier") {
            LabeledContent("Name", value: vm.device.name)
            LabeledContent("Address", value: vm.device.address)
            LabeledContent("Status", value: statusText)
        }
        .listRowBackground(Color(white: 0.1))
    }

    private var statusText: String {
        switch vm.connection {
        case .connected:  return String(localized: "Connected")
        case .lost:       return String(localized: "Reconnecting…")
        case .connecting: return String(localized: "Connecting…")
        case .failed:     return String(localized: "Not connected")
        }
    }

    private var musicServerSection: some View {
        Section {
            if serverAddress.isEmpty {
                NavigationLink("Set up music server") {
                    MusicServerSetupView(onDone: {})
                        .navigationTitle("Music server")
                }
            } else {
                LabeledContent("Address", value: serverAddress)
                LabeledContent("Status", value: serverStatus ?? String(localized: "Checking…"))
                Button("Forget music server", role: .destructive) { serverAddress = "" }
            }
        } header: {
            Text("Music server")
        } footer: {
            Text("Songs are streamed from the music server straight to the amplifier.")
        }
        .listRowBackground(Color(white: 0.1))
    }

    private var harmonySection: some View {
        Section {
            if harmonyHost.isEmpty {
                Button {
                    searchHub()
                } label: {
                    HStack(spacing: 10) {
                        if isSearchingHub { ProgressView().accessibilityHidden(true) }
                        Text(isSearchingHub ? "Searching the network…" : "Search for Harmony Hub")
                    }
                }
                .disabled(isSearchingHub)
                TextField("Hub address", text: $typedHub, prompt: Text(verbatim: "192.168.1.20"))
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .onSubmit { useHub(typedHub.trimmingCharacters(in: .whitespaces)) }
                Button("Use this address") { useHub(typedHub.trimmingCharacters(in: .whitespaces)) }
                if let hubMessage { Text(hubMessage).foregroundColor(.gray) }
            } else {
                LabeledContent("Address", value: harmonyHost)
                LabeledContent("Status", value: harmonyStatusText)
                if vm.harmonyDevices.count > 0 {
                    Picker("Amplifier in Harmony", selection: Binding(
                        get: { vm.harmonyDevice?.id ?? "" },
                        set: { id in if let d = vm.harmonyDevices.first(where: { $0.id == id }) { vm.selectHarmonyDevice(d) } }
                    )) {
                        if vm.harmonyDevice == nil { Text("None").tag("") }
                        ForEach(vm.harmonyDevices) { d in Text(verbatim: d.label).tag(d.id) }
                    }
                }
                Button("Connect again") { Task { await vm.setUpHarmony() } }
                Button("Forget Harmony Hub", role: .destructive) {
                    harmonyHost = ""
                    HarmonySetting.deviceID = ""
                    Task { await vm.setUpHarmony() }
                }
            }
        } header: {
            Text("Harmony Hub")
        } footer: {
            Text("The M-One's real volume, power and inputs only react to infrared. A Logitech Harmony Hub in front of the amplifier sends them. Set up the amplifier in the Harmony app first.")
        }
        .listRowBackground(Color(white: 0.1))
    }

    private var harmonyStatusText: String {
        switch vm.harmonyStatus {
        case .off: return String(localized: "Not set up")
        case .connecting: return String(localized: "Connecting…")
        case .ready: return String(localized: "Ready: \(vm.harmonyDevice?.label ?? "")")
        case .noAmplifier: return String(localized: "Choose the amplifier below")
        case .failed(let message): return message
        }
    }

    private func searchHub() {
        isSearchingHub = true
        hubMessage = nil
        Task {
            let found = await NetworkScanner.findHarmonyHubs()
            isSearchingHub = false
            if let first = found.first {
                useHub(first)
            } else {
                hubMessage = String(localized: "No Harmony Hub found on this network.")
                AccessibilityNotification.Announcement(hubMessage!).post()
            }
        }
    }

    private func useHub(_ host: String) {
        guard !host.isEmpty, !isSearchingHub else { return }
        isSearchingHub = true
        hubMessage = nil
        Task {
            let ok = (try? await HarmonyHub(host: host).provision()) != nil
            isSearchingHub = false
            guard ok else {
                hubMessage = String(localized: "No Harmony Hub answers at this address.")
                AccessibilityNotification.Announcement(hubMessage!).post()
                return
            }
            harmonyHost = host
            AccessibilityNotification.Announcement(String(localized: "Harmony Hub found: \(host)")).post()
            await vm.setUpHarmony()
        }
    }

    private func checkServer() async {
        guard let client = LyrionClient(address: serverAddress) else { serverStatus = nil; return }
        serverStatus = nil
        if let status = try? await client.serverStatus() {
            serverStatus = String(localized: "Lyrion \(status.version), \(status.songs) songs")
        } else {
            serverStatus = String(localized: "Not reachable")
        }
    }

    private var appSection: some View {
        Section {
            Toggle("Connect automatically", isOn: $autoConnect)
            LabeledContent("Version", value: appVersion)
        } header: {
            Text("App")
        } footer: {
            Text("Connects to the last used amplifier when the app starts.")
        }
        .listRowBackground(Color(white: 0.1))
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    private var disconnectSection: some View {
        Section {
            Button("Disconnect", role: .destructive) {
                dismiss()
                onDisconnect()
            }
        }
        .listRowBackground(Color(white: 0.1))
    }
}
