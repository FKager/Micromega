import SwiftUI

struct DiscoveryView: View {
    @ObservedObject var vm: DiscoveryViewModel
    let onSelect: (Device) -> Void

    @State private var showManualEntry = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                headerSection
                    .padding(.top, 60)
                    .padding(.bottom, 40)

                Group {
                    switch vm.state {
                    case .idle:    idleContent
                    case .scanning: scanningContent
                    case .done(let list): foundContent(list)
                    case .error(let msg): errorContent(msg)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .animation(.easeInOut(duration: 0.3), value: stateID)

                Spacer()

                Button {
                    showManualEntry = true
                } label: {
                    Label("Enter IP address manually", systemImage: "network")
                        .font(.subheadline)
                        .foregroundColor(.gray)
                }
                .padding(.bottom, 32)
            }
        }
        .sheet(isPresented: $showManualEntry) {
            ManualEntrySheet(vm: vm) { device in
                showManualEntry = false
                onSelect(device)
            }
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        VStack(spacing: 10) {
            Image(systemName: "hifispeaker.fill")
                .font(.system(size: 56))
                .foregroundStyle(.orange)
            Text("MICROMEGA")
                .font(.system(size: 22, weight: .ultraLight))
                .tracking(10)
                .foregroundColor(.white)
            Text("M-ONE CONTROLLER")
                .font(.system(size: 10, weight: .medium))
                .tracking(5)
                .foregroundColor(Color(white: 0.45))
        }
    }

    private var idleContent: some View {
        VStack(spacing: 28) {
            Text("Find your M-One on the local network")
                .font(.subheadline)
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)

            scanButton

            if !vm.savedDevices.isEmpty { recentDevices }
        }
    }

    private var scanButton: some View {
        Button { vm.startScan() } label: {
            HStack(spacing: 10) {
                Image(systemName: "wifi.circle.fill")
                Text("Scan Network")
            }
            .font(.headline)
            .foregroundColor(.black)
            .frame(width: 220, height: 52)
            .background(Color.orange)
            .clipShape(Capsule())
        }
    }

    private var recentDevices: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("RECENT")
                .font(.caption2)
                .tracking(3)
                .foregroundColor(Color(white: 0.4))
                .padding(.horizontal, 24)

            ForEach(vm.savedDevices) { device in
                DeviceRow(device: device) { onSelect(device) }
                    .contextMenu {
                        Button("Forget Device", systemImage: "trash", role: .destructive) {
                            vm.removeDevice(device)
                        }
                    }
            }
        }
    }

    private var scanningContent: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .stroke(Color.orange.opacity(0.15), lineWidth: 2)
                    .frame(width: 80, height: 80)
                ProgressView()
                    .scaleEffect(1.4)
                    .tint(.orange)
            }
            Text("Scanning local network…")
                .foregroundColor(.gray)
            Button("Cancel") { vm.cancelScan() }
                .foregroundColor(.orange)
                .padding(.top, 8)
        }
    }

    private func foundContent(_ devices: [Device]) -> some View {
        VStack(spacing: 16) {
            Text("\(devices.count) device\(devices.count == 1 ? "" : "s") found")
                .font(.caption)
                .tracking(2)
                .foregroundColor(.gray)

            ForEach(devices) { device in
                DeviceRow(device: device) { onSelect(device) }
            }

            Button { vm.startScan() } label: {
                Label("Scan again", systemImage: "arrow.clockwise")
                    .font(.subheadline)
                    .foregroundColor(.orange)
            }
            .padding(.top, 4)
        }
    }

    private func errorContent(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 44))
                .foregroundColor(Color(white: 0.3))
            Text(message)
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Button { vm.startScan() } label: {
                Label("Try again", systemImage: "arrow.clockwise")
                    .foregroundColor(.orange)
            }
        }
    }

    private var stateID: Int {
        switch vm.state {
        case .idle: return 0
        case .scanning: return 1
        case .done: return 2
        case .error: return 3
        }
    }
}

// MARK: - Device Row

struct DeviceRow: View {
    let device: Device
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: "hifispeaker.fill")
                    .font(.title3)
                    .foregroundColor(.orange)
                    .frame(width: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .foregroundColor(.white)
                        .fontWeight(.medium)
                    Text(device.address)
                        .font(.caption)
                        .foregroundColor(Color(white: 0.45))
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(Color(white: 0.3))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(Color(white: 0.1))
            .cornerRadius(14)
            .padding(.horizontal, 20)
        }
    }
}

// MARK: - Manual Entry Sheet

struct ManualEntrySheet: View {
    @ObservedObject var vm: DiscoveryViewModel
    let onConnect: (Device) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                Form {
                    Section("Device") {
                        TextField("IP Address (e.g. 192.168.1.42)", text: $vm.manualIP)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                        TextField("Port", text: $vm.manualPort)
                            .keyboardType(.numberPad)
                    }
                    .listRowBackground(Color(white: 0.1))

                    Section("Authentication") {
                        HStack {
                            Text("PIN")
                                .foregroundColor(.gray)
                            TextField("1234", text: $vm.pin)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    .listRowBackground(Color(white: 0.1))

                    Section {
                        Button("Connect") {
                            if let d = vm.buildManualDevice() { onConnect(d) }
                        }
                        .foregroundColor(.orange)
                        .disabled(vm.manualIP.isEmpty)
                    }
                    .listRowBackground(Color(white: 0.1))
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Manual Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundColor(.orange)
                }
            }
        }
    }
}
