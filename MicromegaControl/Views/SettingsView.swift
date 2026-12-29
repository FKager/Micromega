import SwiftUI

struct SettingsView: View {
    @ObservedObject var vm: DeviceViewModel
    let onDisconnect: () -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("autoConnect") private var autoConnect = true
    @AppStorage(SavedRecordings.cloudKey) private var saveToICloud = false
    @ObservedObject private var saved = SavedRecordings.shared
    @AppStorage(MusicServerSetting.key) private var serverAddress = ""
    @State private var serverStatus: String?

    var body: some View {
        NavigationStack {
            Form {
                deviceSection
                musicServerSection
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
        // A sheet is outside the control screen, which handles it elsewhere.
        .accessibilityAction(.magicTap) { vm.magicTap() }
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
            Toggle("Save programs in iCloud Drive", isOn: $saveToICloud)
                .disabled(saved.cloudDirectory == nil)
            NavigationLink("Recording log") { RelayLogView() }
            LabeledContent("Version", value: appVersion)
        } header: {
            Text("App")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Connects to the last used amplifier when the app starts.")
                if saved.cloudDirectory == nil {
                    Text("iCloud Drive is not available: sign in to iCloud and turn on iCloud Drive in the iPhone's settings.")
                } else {
                    Text("Saved programs then go to iCloud Drive › Micromega Control and are on your other devices too. Programs saved before stay on this iPhone.")
                }
            }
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

/// What the app's relay did while passing recordings to the amplifier, to
/// share when playback stalls.
struct RelayLogView: View {
    @State private var text = RelayLog.shared.text

    var body: some View {
        ScrollView {
            Text(verbatim: text.isEmpty ? String(localized: "Nothing logged yet.") : text)
                .font(.caption.monospaced())
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding()
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle("Recording log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Refresh") { text = RelayLog.shared.text }
                ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up") }
                    .disabled(text.isEmpty)
            }
        }
    }
}
