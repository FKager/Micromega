import SwiftUI

struct SettingsView: View {
    @ObservedObject var vm: DeviceViewModel
    let onDisconnect: () -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("autoConnect") private var autoConnect = true
    @State private var sleepMinutes = 30

    var body: some View {
        NavigationStack {
            Form {
                deviceSection
                if !vm.eqPresets.isEmpty { eqSection }
                sleepSection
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
        }
    }

    // MARK: - Sections

    private var deviceSection: some View {
        Section("Amplifier") {
            LabeledContent("Name", value: vm.device.name)
            LabeledContent("Address", value: vm.device.address)
            LabeledContent("Status", value: statusText)
            LabeledContent("Maximum volume", value: "\(vm.maxVolume)")
            LabeledContent("Firmware", value: vm.firmwareVersion.isEmpty ? "–" : vm.firmwareVersion)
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

    private var eqSection: some View {
        Section("Equalizer") {
            ForEach(vm.eqPresets) { preset in
                Button {
                    vm.setEQPreset(preset.id)
                } label: {
                    HStack {
                        Text(verbatim: preset.label)
                            .foregroundColor(.white)
                        Spacer()
                        if vm.eqPreset == preset.id {
                            Image(systemName: "checkmark")
                                .foregroundColor(.orange)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityAddTraits(vm.eqPreset == preset.id ? .isSelected : [])
            }
        }
        .listRowBackground(Color(white: 0.1))
    }

    private var sleepSection: some View {
        Section {
            if vm.sleepRemaining > 0 {
                LabeledContent("Remaining", value: Duration.seconds(vm.sleepRemaining)
                    .formatted(.units(allowed: [.hours, .minutes], width: .wide)))
            }
            Stepper(value: $sleepMinutes, in: 15...180, step: 15) {
                Text("\(sleepMinutes) minutes")
            }
            Button("Start sleep timer") {
                vm.setSleepTimer(minutes: sleepMinutes)
            }
            if vm.sleepRemaining > 0 {
                Button("Cancel sleep timer", role: .destructive) {
                    vm.setSleepTimer(minutes: 0)
                }
            }
        } header: {
            Text("Sleep timer")
        } footer: {
            Text("The amplifier switches to standby when the timer ends.")
        }
        .listRowBackground(Color(white: 0.1))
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
