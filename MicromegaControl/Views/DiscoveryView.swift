import SwiftUI

struct DiscoveryView: View {
    @ObservedObject var vm: DiscoveryViewModel
    let onSelect: (Device) -> Void

    @State private var showManualEntry = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 22
    @ScaledMetric(relativeTo: .largeTitle) private var logoSize: CGFloat = 56

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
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
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: stateID)

                    Spacer(minLength: 32)

                    Button {
                        showManualEntry = true
                    } label: {
                        Label("Enter IP address", systemImage: "network")
                            .font(.subheadline)
                            .foregroundColor(Color(white: 0.75))
                            .frame(minHeight: 44)
                            .padding(.horizontal, 12)
                            .contentShape(Rectangle())
                    }
                    .padding(.bottom, 32)
                }
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
        .background(Color.black.ignoresSafeArea())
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
                .font(.system(size: logoSize))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(verbatim: "MICROMEGA")
                .font(.system(size: titleSize, weight: .ultraLight))
                .tracking(dynamicTypeSize > .large ? 2 : 10)
                .foregroundColor(.white)
            Text(verbatim: "CONTROL")
                .font(.footnote.weight(.medium))
                .tracking(dynamicTypeSize > .large ? 0 : 4)
                .foregroundColor(Color(white: 0.6))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Micromega Control"))
        .accessibilityHint("Remote control for the Micromega M-One")
        .accessibilityAddTraits(.isHeader)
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
                    .accessibilityHidden(true)
                Text("Search network")
            }
            .font(.headline)
            .foregroundColor(.black)
            .frame(minWidth: 220, minHeight: 52)
            .padding(.horizontal, 8)
            .background(Color.orange)
            .clipShape(Capsule())
        }
    }

    private var recentDevices: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("RECENT")
                .font(.caption2)
                .tracking(dynamicTypeSize.isAccessibilitySize ? 0 : 3)
                .foregroundColor(Color(white: 0.6))
                .padding(.horizontal, 24)
                .accessibilityLabel("Recent amplifiers")
                .accessibilityAddTraits(.isHeader)

            ForEach(vm.savedDevices) { device in
                DeviceRow(device: device) { onSelect(device) }
                    .contextMenu {
                        Button("Forget amplifier", systemImage: "trash", role: .destructive) {
                            vm.removeDevice(device)
                        }
                    }
                    .accessibilityAction(named: "Forget amplifier") { vm.removeDevice(device) }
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
            .accessibilityHidden(true)
            Text("Searching the network…")
                .foregroundColor(.gray)
            Button("Cancel") { vm.cancelScan() }
                .foregroundColor(.orange)
                .padding(.top, 8)
        }
    }

    private func foundContent(_ devices: [Device]) -> some View {
        VStack(spacing: 16) {
            Text("\(devices.count) amplifiers found")
                .font(.caption)
                .tracking(2)
                .foregroundColor(.gray)
                .accessibilityAddTraits(.isHeader)

            ForEach(devices) { device in
                DeviceRow(device: device) { onSelect(device) }
            }

            Button { vm.startScan() } label: {
                Label("Search again", systemImage: "arrow.clockwise")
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
                .foregroundColor(Color(white: 0.4))
                .accessibilityHidden(true)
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
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: device.name)
                        .foregroundColor(.white)
                        .fontWeight(.medium)
                    Text(verbatim: device.address)
                        .font(.caption)
                        .foregroundColor(Color(white: 0.6))
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(Color(white: 0.4))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(Color(white: 0.1))
            .cornerRadius(14)
            .padding(.horizontal, 20)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Connects to this amplifier")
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
                    Section {
                        TextField("IP address", text: $vm.manualIP, prompt: Text(verbatim: "192.168.1.42"))
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                            .onSubmit(connect)
                    } header: {
                        Text("Amplifier")
                    } footer: {
                        Text("The address of the M-One in your network.")
                    }
                    .listRowBackground(Color(white: 0.1))

                    Section {
                        Button(action: connect) {
                            HStack(spacing: 10) {
                                if vm.isCheckingManual { ProgressView().accessibilityHidden(true) }
                                Text(vm.isCheckingManual ? "Checking…" : "Connect")
                            }
                        }
                        .foregroundColor(.orange)
                        .disabled(vm.manualIP.isEmpty || vm.isCheckingManual)
                        if let error = vm.manualError {
                            Text(error).foregroundColor(.gray)
                        }
                    }
                    .listRowBackground(Color(white: 0.1))
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Enter address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.tint(.white)
                }
            }
        }
    }

    private func connect() {
        Task { if let d = await vm.checkManualAddress() { onConnect(d) } }
    }
}
