import SwiftUI

struct DeviceControlView: View {
    @ObservedObject var vm: DeviceViewModel
    let onDisconnect: () -> Void

    @State private var showRadio    = false
    @State private var showLibrary  = false
    @State private var showAppleMusic = false
    @State private var showSettings = false
    @State private var showRemote   = false
    @State private var localVolume: Double = 0
    @State private var isDragging = false
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .largeTitle) private var volumeFontSize: CGFloat = 48
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @AccessibilityFocusState private var focusedTrigger: Trigger?
    private enum Trigger: Hashable { case radio, library, appleMusic, settings, remote }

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
                            if vm.usesInfraredVolume { infraredVolumeSection } else { volumeSection }
                            if vm.canPlay {
                                playbackControls
                            }
                            controlButtons
                            if vm.harmonyDevice != nil { amplifierButtons }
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
        .sheet(isPresented: $showRadio, onDismiss: { restoreFocus(.radio) }) {
            RadioView(vm: vm)
        }
        .sheet(isPresented: $showLibrary, onDismiss: { restoreFocus(.library) }) {
            LibraryView(vm: vm)
        }
        .sheet(isPresented: $showAppleMusic, onDismiss: { restoreFocus(.appleMusic) }) {
            AppleMusicView(vm: vm)
        }
        .sheet(isPresented: $showRemote, onDismiss: { restoreFocus(.remote) }) {
            RemoteView(vm: vm)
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
                    if vm.isConnected {
                        Text(vm.transportDescription)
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

            Button { showSettings = true } label: {
                Image(systemName: "gearshape")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Settings")
            .accessibilityFocused($focusedTrigger, equals: .settings)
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
        case .connected:  return vm.transportDescription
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
                case .increment: vm.setVolume(vm.volume + vm.volumeStep)
                case .decrement: vm.setVolume(vm.volume - vm.volumeStep)
                @unknown default: break
                }
                localVolume = Double(vm.volume)
            }
            .accessibilityAction(named: vm.isMuted ? Text("Unmute") : Text("Mute")) { vm.toggleMute() }

            HStack(spacing: 14) {
                volumeStepButton(icon: "minus", step: -vm.volumeStep)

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

                volumeStepButton(icon: "plus", step: vm.volumeStep)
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
            if let mute = vm.harmonyDevice?.mute {
                // Infrared mute: the amplifier does not report its state.
                ControlTile(
                    icon: "speaker.slash",
                    label: "Mute",
                    isActive: false,
                    activeColor: .orange,
                    isToggle: false,
                    action: { vm.press(mute) }
                )
                .accessibilityHint("Mutes or unmutes the amplifier through the Harmony Hub")
            } else {
                ControlTile(
                    icon: vm.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    label: "Mute",
                    stateText: vm.isMuted ? "On" : "Off",
                    isActive: vm.isMuted,
                    activeColor: .orange,
                    action: { vm.toggleMute() }
                )
            }
            ControlTile(
                icon: "radio",
                label: "Radio",
                isActive: false,
                activeColor: .orange,
                isToggle: false,
                action: { showRadio = true }
            )
            .accessibilityFocused($focusedTrigger, equals: .radio)
            ControlTile(
                icon: "music.note.list",
                label: "Music library",
                isActive: false,
                activeColor: .orange,
                isToggle: false,
                action: { showLibrary = true }
            )
            .accessibilityFocused($focusedTrigger, equals: .library)
            ControlTile(
                icon: "applelogo",
                label: "Apple Music",
                isActive: vm.source == .appleMusic,
                activeColor: .orange,
                isToggle: false,
                action: { showAppleMusic = true }
            )
            .accessibilityFocused($focusedTrigger, equals: .appleMusic)
        }
    }

    /// Second row, only with a Harmony Hub: power and the full remote.
    private var amplifierButtons: some View {
        HStack(spacing: 12) {
            if vm.canTogglePower {
                ControlTile(
                    icon: "power",
                    label: "Power",
                    isActive: false,
                    activeColor: .green,
                    isToggle: false,
                    action: { vm.press(vm.harmonyDevice?.powerToggle ?? vm.harmonyDevice?.powerOn) }
                )
                .accessibilityHint("Switches the amplifier on or off through the Harmony Hub")
            }
            ControlTile(
                icon: "av.remote",
                label: "Remote control",
                isActive: false,
                activeColor: .orange,
                isToggle: false,
                action: { showRemote = true }
            )
            .accessibilityFocused($focusedTrigger, equals: .remote)
        }
    }

    // MARK: - Infrared volume

    /// Volume through the Harmony Hub: steps only, the level is not known.
    private var infraredVolumeSection: some View {
        VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("VOLUME")
                    .font(.footnote)
                    .tracking(dynamicTypeSize.isAccessibilitySize ? 0 : 2)
                    .foregroundColor(Color(white: 0.6))
                Text("Via Harmony Hub")
                    .font(.title3)
                    .foregroundColor(.white)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Volume")
            .accessibilityValue("Via Harmony Hub")
            .accessibilityHint("Swipe up or down to change the volume")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: vm.infraredVolume(up: true)
                case .decrement: vm.infraredVolume(up: false)
                @unknown default: break
                }
            }

            HStack(spacing: 14) {
                infraredStepButton(up: false)
                infraredStepButton(up: true)
            }
        }
        .padding(20)
        .background(Color(white: 0.1))
        .cornerRadius(18)
    }

    private func infraredStepButton(up: Bool) -> some View {
        Button { vm.infraredVolume(up: up) } label: {
            Label(up ? "Louder" : "Quieter", systemImage: up ? "plus" : "minus")
                .font(.headline)
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Color(white: 0.18))
                .clipShape(Capsule())
        }
        .accessibilityLabel(up ? Text("Louder") : Text("Quieter"))
        .accessibilityInputLabels(up ? [Text("Louder"), Text("Volume up")] : [Text("Quieter"), Text("Volume down")])
        .buttonRepeatBehavior(.enabled)
    }

    // MARK: - Playback

    private var playbackControls: some View {
        VStack(spacing: 14) {
            if vm.canSeek {
                PositionBar(vm: vm)
            }
            HStack(spacing: vm.canSeek ? 18 : 32) {
                if vm.canSeek {
                    playbackButton(icon: "gobackward.15", size: 22, label: "Back 15 seconds") { vm.skip(by: -15) }
                }
                playbackButton(icon: "backward.fill", size: 22, label: "Previous",
                               enabled: vm.canGoBack) { vm.previous() }
                playbackButton(icon: vm.isPlaying ? (vm.currentItem?.isRadio == true ? "stop.fill" : "pause.fill") : "play.fill",
                               size: 44,
                               label: vm.isPlaying ? (vm.currentItem?.isRadio == true ? "Stop" : "Pause") : "Play") {
                    vm.togglePlayPause()
                }
                playbackButton(icon: "forward.fill", size: 22, label: "Next", enabled: vm.hasNext) { vm.next() }
                if vm.canSeek {
                    playbackButton(icon: "goforward.30", size: 22, label: "Forward 30 seconds") { vm.skip(by: 30) }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(Color(white: 0.1))
        .cornerRadius(18)
    }

    private func playbackButton(icon: String, size: CGFloat, label: LocalizedStringKey, enabled: Bool = true,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size))
                .foregroundColor(size > 30 ? .orange : .white)
                .opacity(enabled ? 1 : 0.35)
                .frame(minWidth: 44, minHeight: 44)
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

// MARK: - Position

/// Where in the recording or song playback is; drag to jump. With VoiceOver,
/// swipe up or down to jump five minutes.
struct PositionBar: View {
    @ObservedObject var vm: DeviceViewModel
    @State private var dragValue: Double?

    private let step: Double = 300

    var body: some View {
        VStack(spacing: 4) {
            Slider(value: Binding(get: { dragValue ?? vm.track.position }, set: { dragValue = $0 }),
                   in: 0...max(vm.duration, 1)) { editing in
                if !editing, let value = dragValue {
                    vm.seek(to: value)
                    dragValue = nil
                }
            }
            .tint(.orange)
            HStack {
                Text(verbatim: DeviceViewModel.clock(dragValue ?? vm.track.position))
                Spacer()
                Text(verbatim: "-" + DeviceViewModel.clock(vm.duration - (dragValue ?? vm.track.position)))
            }
            .font(.caption.monospacedDigit())
            .foregroundColor(Color(white: 0.65))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position")
        .accessibilityValue(vm.positionDescription)
        .accessibilityHint("Swipe up or down to jump five minutes")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: vm.skip(by: step)
            case .decrement: vm.skip(by: -step)
            @unknown default: break
            }
        }
    }
}

// MARK: - Control Tile

struct ControlTile: View {
    let icon: String
    let label: LocalizedStringKey
    var stateText: LocalizedStringKey? = nil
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
        .accessibilityValue(stateText.map { Text($0) } ?? Text(verbatim: ""))
        .accessibilityAddTraits(isToggle ? [.isButton, .isToggle] : .isButton)
    }
}
