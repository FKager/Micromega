import SwiftUI

struct DeviceControlView: View {
    @ObservedObject var vm: DeviceViewModel
    let onDisconnect: () -> Void

    @State private var showInputSelector = false
    @State private var showSettings      = false
    @State private var localVolume: Double = 0
    @State private var isDragging = false
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .largeTitle) private var volumeFontSize: CGFloat = 48
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @AccessibilityFocusState private var focusedTrigger: Trigger?
    private enum Trigger: Hashable { case inputs, settings }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(white: 0.08), Color.black],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar

                if vm.connection == .lost {
                    lostBanner
                }

                if vm.isConnected {
                    ScrollView {
                        VStack(spacing: 20) {
                            NowPlayingView(vm: vm)
                            volumeSection
                            controlButtons
                            if vm.playStatus > 0 {
                                playbackControls
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 20)
                        .frame(maxWidth: 560)
                        .frame(maxWidth: .infinity)
                    }
                } else if case .failed(let message) = vm.connection {
                    failedView(message)
                } else {
                    connectingView
                }
            }
        }
        .sheet(isPresented: $showInputSelector, onDismiss: { restoreFocus(.inputs) }) {
            InputSelectorView(vm: vm)
        }
        .sheet(isPresented: $showSettings, onDismiss: { restoreFocus(.settings) }) {
            SettingsView(vm: vm, onDisconnect: onDisconnect)
        }
        .onAppear { localVolume = Double(vm.volume) }
        .onChange(of: vm.volume) { _, v in
            if !isDragging { localVolume = Double(v) }
        }
        .onChange(of: scenePhase) { _, phase in
            vm.setActive(phase == .active)
        }
        .alert("Error", isPresented: .init(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )) {
            Button("OK") { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }

    private func restoreFocus(_ trigger: Trigger) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            focusedTrigger = trigger
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(vm.device.name)
                    .font(.headline)
                    .foregroundColor(.white)
                HStack(spacing: 5) {
                    Circle()
                        .fill(vm.connection == .connected ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    if vm.isConnected && !vm.isPoweredOn {
                        Text("Standby")
                    } else if vm.isConnected {
                        Image(systemName: vm.currentModeIcon)
                            .font(.caption2)
                        Text(vm.currentModeName)
                    } else {
                        Text("Connecting…")
                    }
                }
                .font(.caption)
                .foregroundColor(.gray)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(vm.device.name)
            .accessibilityValue(headerStatus)
            .accessibilityAddTraits(.isHeader)

            Spacer()

            HStack(spacing: 8) {
                Button { showInputSelector = true } label: {
                    Image(systemName: "rectangle.on.rectangle.angled")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Inputs")
                .accessibilityFocused($focusedTrigger, equals: .inputs)
                .disabled(!vm.isConnected)
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Settings")
                .accessibilityFocused($focusedTrigger, equals: .settings)
            }
            .foregroundColor(.white)
        }
        .padding(.leading, 20)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .background(Color(white: 0.08))
    }

    private var headerStatus: String {
        switch vm.connection {
        case .connecting: return String(localized: "Connecting…")
        case .failed:     return String(localized: "Not connected")
        case .lost:       return String(localized: "Connection lost")
        case .connected:
            return vm.isPoweredOn ? vm.currentModeName : String(localized: "Standby")
        }
    }

    // MARK: - Connection states

    private var connectingView: some View {
        VStack(spacing: 20) {
            Spacer()
            ProgressView()
                .scaleEffect(1.5)
                .tint(.orange)
                .accessibilityHidden(true)
            Text("Connecting to \(vm.device.address)…")
                .foregroundColor(Color(white: 0.6))
            Button("Cancel", action: onDisconnect)
                .foregroundColor(.orange)
                .padding(.top, 8)
            Spacer()
        }
        .padding(.horizontal, 32)
    }

    private func failedView(_ message: String) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 44))
                .foregroundColor(.orange)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text("Couldn't connect to \(vm.device.address)")
                    .font(.headline)
                    .foregroundColor(.white)
                Text(message)
                    .font(.subheadline)
                    .foregroundColor(.gray)
            }
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
            HStack(spacing: 16) {
                Button("Back", action: onDisconnect)
                    .buttonStyle(.bordered)
                    .tint(.gray)
                Button("Retry") { Task { await vm.connect() } }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .foregroundColor(.black)
            }
            .padding(.top, 8)
            Spacer()
        }
        .padding(.horizontal, 32)
    }

    private var lostBanner: some View {
        HStack(spacing: 8) {
            ProgressView().tint(.black).scaleEffect(0.8)
                .accessibilityHidden(true)
            Text("Connection lost, reconnecting…")
                .font(.footnote.weight(.medium))
        }
        .foregroundColor(.black)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.orange)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Volume

    private var volumeSection: some View {
        VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("VOLUME")
                    .font(.footnote)
                    .tracking(dynamicTypeSize.isAccessibilitySize ? 0 : 2)
                    .foregroundColor(Color(white: 0.6))
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Group {
                        if vm.isMuted { Text("MUTED") } else { Text(verbatim: "\(vm.volume)") }
                    }
                    .font(.system(size: volumeFontSize, weight: .thin, design: .rounded))
                    .foregroundColor(vm.isMuted ? .orange : .white)
                    .contentTransition(.numericText())
                    .animation(.easeInOut(duration: 0.1), value: vm.volume)
                    Text(verbatim: "/ \(vm.maxVolume)")
                        .font(.callout)
                        .foregroundColor(Color(white: 0.7))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // One adjustable element for VoiceOver: swipe up/down = one step.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Volume")
            .accessibilityValue(vm.volumeDescription)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: vm.setVolume(vm.volume + 1)
                case .decrement: vm.setVolume(vm.volume - 1)
                @unknown default: break
                }
                localVolume = Double(vm.volume)
            }
            .accessibilityAction(named: vm.isMuted ? Text("Unmute") : Text("Mute")) { vm.toggleMute() }

            HStack(spacing: 14) {
                volumeStepButton(icon: "minus", step: -1)

                Slider(value: $localVolume, in: 0...Double(max(vm.maxVolume, 1)), step: 1) { editing in
                    isDragging = editing
                    if !editing { vm.setVolume(Int(localVolume)) }
                }
                .tint(.orange)
                .onChange(of: localVolume) { _, v in
                    if isDragging { vm.setVolume(Int(v)) }
                }
                // The adjustable element above replaces the slider for VoiceOver.
                .accessibilityHidden(true)

                volumeStepButton(icon: "plus", step: 1)
            }
        }
        .padding(20)
        .background(Color(white: 0.1))
        .cornerRadius(18)
    }

    private func volumeStepButton(icon: String, step: Int) -> some View {
        Button {
            vm.setVolume(vm.volume + step)
            localVolume = Double(vm.volume)
        } label: {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundColor(.white)
                .frame(minWidth: 44, minHeight: 44)
                .background(Color(white: 0.18))
                .clipShape(Circle())
        }
        .accessibilityLabel(step > 0 ? Text("Louder") : Text("Quieter"))
        .accessibilityInputLabels(step > 0 ? [Text("Louder"), Text("Volume up")] : [Text("Quieter"), Text("Volume down")])
        .buttonRepeatBehavior(.enabled)
    }

    // MARK: - Control Buttons

    private var controlButtons: some View {
        HStack(spacing: 12) {
            ControlTile(
                icon: "power",
                label: "Power",
                stateText: vm.isPoweredOn ? "On" : "Standby",
                isActive: vm.isPoweredOn,
                activeColor: .green,
                action: { vm.togglePower() }
            )
            ControlTile(
                icon: vm.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                label: "Mute",
                stateText: vm.isMuted ? "On" : "Off",
                isActive: vm.isMuted,
                activeColor: .orange,
                action: { vm.toggleMute() }
            )
            ControlTile(
                icon: "rectangle.on.rectangle.angled",
                label: "Input",
                stateText: LocalizedStringKey(vm.currentModeName),
                isActive: false,
                activeColor: .blue,
                isToggle: false,
                action: { showInputSelector = true }
            )
        }
    }

    // MARK: - Playback

    private var playbackControls: some View {
        HStack(spacing: 32) {
            playbackButton(icon: "backward.fill", size: 22, label: "Previous") {
                vm.playControl(.previous)
            }
            playbackButton(icon: vm.isPlaying ? "pause.fill" : "play.fill", size: 44,
                           label: vm.isPlaying ? "Pause" : "Play") {
                vm.playControl(vm.isPlaying ? .pause : .play)
            }
            playbackButton(icon: "forward.fill", size: 22, label: "Next") {
                vm.playControl(.next)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(Color(white: 0.1))
        .cornerRadius(18)
    }

    private func playbackButton(icon: String, size: CGFloat, label: LocalizedStringKey,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size))
                .foregroundColor(size > 30 ? .orange : .white)
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(label)
    }
}

// MARK: - Control Tile

struct ControlTile: View {
    let icon: String
    let label: LocalizedStringKey
    let stateText: LocalizedStringKey
    let isActive: Bool
    let activeColor: Color
    var isToggle = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundColor(isActive ? activeColor : Color(white: 0.7))
                Text(label)
                    .font(.caption)
                    .foregroundColor(Color(white: 0.7))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 76)
            .padding(.vertical, 4)
            .background(Color(white: 0.1))
            .cornerRadius(14)
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(isActive ? activeColor.opacity(0.5) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(stateText)
        .accessibilityAddTraits(isToggle ? [.isButton, .isToggle] : .isButton)
    }
}
