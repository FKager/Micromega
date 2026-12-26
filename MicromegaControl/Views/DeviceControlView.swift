import SwiftUI

struct DeviceControlView: View {
    @ObservedObject var vm: DeviceViewModel
    let onDisconnect: () -> Void

    @State private var showRadio    = false
    @State private var showTV       = false
    @State private var tvPath: [TVRoute] = []
    @State private var showLibrary  = false
    @State private var showAppleMusic = false
    @State private var showSettings = false
    @State private var radioPath: [RadioRoute] = []
    @State private var libraryPath: [LibraryRoute] = []
    /// The sheet was opened by "Back", so focus returns there.
    @State private var openedByBack = false
    @State private var localVolume: Double = 0
    @State private var isDragging = false
    @StateObject private var output = AudioOutput()
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .largeTitle) private var volumeFontSize: CGFloat = 48
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @AccessibilityFocusState private var focusedTrigger: Trigger?
    private enum Trigger: Hashable { case radio, tv, library, appleMusic, settings, back }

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
                            destinationPicker
                            NowPlayingView(vm: vm)
                            volumeSection
                            if vm.canPlay {
                                playbackControls
                            }
                            controlButtons
                            if output.isAirPlay && !(vm.source == .appleMusic && vm.isPlaying) {
                                AirPlayOutputBanner(deviceName: output.name)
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
        .simultaneousGesture(edgeSwipeBack, including: canGoBack ? .all : .subviews)
        // VoiceOver's two-finger scrub goes back too.
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { if canGoBack { goBack() } }
        .sheet(isPresented: $showRadio, onDismiss: { restoreFocus(.radio) }) {
            RadioView(vm: vm, path: radioPath)
        }
        .sheet(isPresented: $showTV, onDismiss: { restoreFocus(.tv) }) {
            TVView(vm: vm, path: tvPath)
        }
        .sheet(isPresented: $showLibrary, onDismiss: { restoreFocus(.library) }) {
            LibraryView(vm: vm, path: libraryPath)
        }
        .sheet(isPresented: $showAppleMusic, onDismiss: { restoreFocus(.appleMusic) }) {
            AppleMusicView(vm: vm)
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
        let target = openedByBack && vm.playOrigin != nil ? .back : trigger
        openedByBack = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            focusedTrigger = target
        }
    }

    private var canGoBack: Bool { vm.isConnected && vm.playOrigin != nil }

    /// Swipe right from the leading edge, as on a navigation stack.
    private var edgeSwipeBack: some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: .global)
            .onEnded { drag in
                let fromEdge = drag.startLocation.x < 24
                let horizontal = drag.translation.width > 80
                    && abs(drag.translation.height) < drag.translation.width / 2
                if canGoBack && fromEdge && horizontal { goBack() }
            }
    }

    /// Opens the list the playing item was chosen from, at the same screen.
    private func goBack() {
        switch vm.playOrigin {
        case .radio(let path):   radioPath = path; showRadio = true
        case .tv(let path):      tvPath = path; showTV = true
        case .library(let path): libraryPath = path; showLibrary = true
        case .appleMusic:        showAppleMusic = true
        case nil:                return
        }
        openedByBack = true
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 4) {
            if canGoBack {
                backButton
            }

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
        .padding(.leading, canGoBack ? 4 : 20)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .background(Color(white: 0.08))
    }

    /// Like a navigation bar's back button: top leading, chevron and "Back".
    private var backButton: some View {
        Button(action: goBack) {
            HStack(spacing: 3) {
                Image(systemName: "chevron.backward")
                    .font(.body.weight(.semibold))
                Text("Back")
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .foregroundColor(.orange)
        .keyboardShortcut("[", modifiers: .command)
        .accessibilityHint("Opens the list you chose this from")
        .accessibilityFocused($focusedTrigger, equals: .back)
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
            ControlTile(
                icon: vm.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                label: "Mute",
                stateText: vm.isMuted ? "On" : "Off",
                isActive: vm.isMuted,
                activeColor: .orange,
                action: { vm.toggleMute() }
            )
            ControlTile(
                icon: "radio",
                label: "Radio",
                isActive: false,
                activeColor: .orange,
                isToggle: false,
                action: { radioPath = []; showRadio = true }
            )
            .accessibilityFocused($focusedTrigger, equals: .radio)
            ControlTile(
                icon: "tv",
                label: "TV",
                isActive: false,
                activeColor: .orange,
                isToggle: false,
                action: { tvPath = []; showTV = true }
            )
            .accessibilityFocused($focusedTrigger, equals: .tv)
            ControlTile(
                icon: "music.note.list",
                label: "Music library",
                isActive: false,
                activeColor: .orange,
                isToggle: false,
                action: { libraryPath = []; showLibrary = true }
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

    // MARK: - Destination

    /// Plays on the amplifier or on this iPhone.
    private var destinationPicker: some View {
        Picker("Play on", selection: Binding(get: { vm.destination }, set: { vm.setDestination($0) })) {
            Text(verbatim: vm.device.name).tag(DeviceViewModel.Destination.amplifier)
            Text("This iPhone").tag(DeviceViewModel.Destination.phone)
        }
        .pickerStyle(.segmented)
        .accessibilityHint("Where radio, TV and the music library play")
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
                if !vm.isLiveRadio {
                    playbackButton(icon: "backward.fill", size: 22, label: "Previous",
                                   enabled: vm.canGoBack) { vm.previous() }
                }
                playbackButton(icon: vm.isPlaying ? (vm.currentItem?.isRadio == true ? "stop.fill" : "pause.fill") : "play.fill",
                               size: 44,
                               label: vm.isPlaying ? (vm.currentItem?.isRadio == true ? "Stop" : "Pause") : "Play") {
                    vm.togglePlayPause()
                }
                if !vm.isLiveRadio {
                    playbackButton(icon: "forward.fill", size: 22, label: "Next", enabled: vm.hasNext) { vm.next() }
                }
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
