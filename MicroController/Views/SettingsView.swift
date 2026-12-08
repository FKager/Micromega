import SwiftUI

struct SettingsView: View {
    @ObservedObject var vm: DeviceViewModel
    let onDisconnect: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showSleepTimer = false
    @State private var sleepMinutes  = 30

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                Form {
                    deviceSection
                    volumeSection
                    if !vm.eqPresets.isEmpty { eqSection }
                    sleepSection
                    aboutSection
                    disconnectSection
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.foregroundColor(.orange)
                }
            }
        }
    }

    // MARK: - Sections

    private var deviceSection: some View {
        Section("Device") {
            InfoRow("Name",    vm.device.name)
            InfoRow("Address", vm.device.address)
            InfoRow("Status",  vm.connection == .connected ? "Connected" : vm.isConnected ? "Reconnecting…" : "Disconnected")
            if !vm.firmwareVersion.isEmpty {
                InfoRow("Firmware", vm.firmwareVersion)
            }
        }
        .listRowBackground(Color(white: 0.1))
    }

    private var volumeSection: some View {
        Section("Volume") {
            InfoRow("Device Max", "\(vm.maxVolume)")
        }
        .listRowBackground(Color(white: 0.1))
    }

    private var eqSection: some View {
        Section("Equalizer") {
            ForEach(vm.eqPresets) { preset in
                Button {
                    vm.setEQPreset(preset.id)
                } label: {
                    HStack {
                        Text(preset.label)
                            .foregroundColor(.white)
                        Spacer()
                        if vm.eqPreset == preset.id {
                            Image(systemName: "checkmark")
                                .foregroundColor(.orange)
                        }
                    }
                }
            }
        }
        .listRowBackground(Color(white: 0.1))
    }

    private var sleepSection: some View {
        Section("Sleep Timer") {
            if vm.sleepRemaining > 0 {
                InfoRow("Remaining", Duration.seconds(vm.sleepRemaining)
                    .formatted(.time(pattern: .hourMinuteSecond)))
            }
            Stepper(value: $sleepMinutes, in: 15...180, step: 15) {
                Text("\(sleepMinutes) minutes")
                    .foregroundColor(.white)
            }
            Button("Set Sleep Timer") {
                vm.setSleepTimer(minutes: sleepMinutes)
            }
            .foregroundColor(.orange)
            if vm.sleepRemaining > 0 {
                Button("Cancel Sleep Timer") {
                    vm.setSleepTimer(minutes: 0)
                }
                .foregroundColor(.gray)
            }
        }
        .listRowBackground(Color(white: 0.1))
    }

    private var aboutSection: some View {
        Section("About") {
            InfoRow("Protocol", "Frontier Silicon FSAPI")
            InfoRow("App", "MicroController v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")")
        }
        .listRowBackground(Color(white: 0.1))
    }

    private var disconnectSection: some View {
        Section {
            Button("Disconnect") {
                onDisconnect()
                dismiss()
            }
            .foregroundColor(.red)
        }
        .listRowBackground(Color(white: 0.1))
    }
}

// MARK: - Info Row

struct InfoRow: View {
    let label: String
    let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack {
            Text(label)
                .foregroundColor(Color(white: 0.5))
            Spacer()
            Text(value)
                .foregroundColor(.white)
        }
    }
}
