import SwiftUI

struct DeviceControlView: View {
    @ObservedObject var vm: DeviceViewModel
    let onDisconnect: () -> Void

    @State private var showInputSelector = false
    @State private var showSettings      = false
    @State private var localVolume: Double = 0
    @State private var isDragging = false
    @Environment(\.scenePhase) private var scenePhase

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
                                .padding(.horizontal)
                            volumeSection
                                .padding(.horizontal)
                            controlButtons
                                .padding(.horizontal)
                            if vm.playStatus > 0 {
                                playbackControls
                                    .padding(.horizontal)
                            }
                        }
                        .padding(.vertical, 20)
                    }
                } else if case .failed(let message) = vm.connection {
                    failedView(message)
                } else {
                    connectingView
                }
            }
        }
        .sheet(isPresented: $showInputSelector) {
            InputSelectorView(vm: vm)
        }
        .sheet(isPresented: $showSettings) {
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
                            .font(.caption)
                            .foregroundColor(.gray)
                    } else if vm.isConnected {
                        Image(systemName: vm.currentModeIcon)
                            .font(.caption2)
                            .foregroundColor(.gray)
                        Text(vm.currentModeName)
                            .font(.caption)
                            .foregroundColor(.gray)
                    } else {
                        Text("Connecting…")
                            .font(.caption)
                            .foregroundColor(.gray)
                    }
                }
            }

            Spacer()

            HStack(spacing: 20) {
                Button { showInputSelector = true } label: {
                    Image(systemName: "rectangle.on.rectangle.angled")
                        .foregroundColor(.white)
                }
                .accessibilityLabel("Inputs")
                .disabled(!vm.isConnected)
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape")
                        .foregroundColor(.white)
                }
                .accessibilityLabel("Settings")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Color(white: 0.08))
    }

    // MARK: - Connecting

    private var connectingView: some View {
        VStack(spacing: 20) {
            Spacer()
            ProgressView().scaleEffect(1.5).tint(.orange)
            Text("Connecting to \(vm.device.address)…")
                .foregroundColor(Color(white: 0.4))
            Button("Cancel", action: onDisconnect)
                .foregroundColor(.orange)
                .padding(.top, 8)
            Spacer()
        }
    }

    private func failedView(_ message: String) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 44))
                .foregroundColor(.orange)
            Text("Couldn't connect to \(vm.device.address)")
                .font(.headline)
                .foregroundColor(.white)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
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
    }

    private var lostBanner: some View {
        HStack(spacing: 8) {
            ProgressView().tint(.black).scaleEffect(0.8)
            Text("Connection lost — reconnecting…")
                .font(.footnote.weight(.medium))
        }
        .foregroundColor(.black)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.orange)
    }

    // MARK: - Volume

    private var volumeSection: some View {
        VStack(spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("VOLUME")
                        .font(.caption2)
                        .tracking(3)
                        .foregroundColor(Color(white: 0.4))
                    Text(vm.isMuted ? "MUTED" : "\(vm.volume)")
                        .font(.system(size: 48, weight: .thin, design: .rounded))
                        .foregroundColor(vm.isMuted ? .orange : .white)
                        .contentTransition(.numericText())
                        .animation(.easeInOut(duration: 0.1), value: vm.volume)
                }
                Spacer()
                Text("/ \(vm.maxVolume)")
                    .font(.caption)
                    .foregroundColor(Color(white: 0.3))
            }

            HStack(spacing: 14) {
                volumeStepButton(icon: "minus", step: -1)

                Slider(value: $localVolume, in: 0...Double(vm.maxVolume), step: 1) { editing in
                    isDragging = editing
                    if !editing { vm.setVolume(Int(localVolume)) }
                }
                .tint(.orange)
                .onChange(of: localVolume) { _, v in
                    if isDragging { vm.setVolume(Int(v)) }
                }
                .accessibilityLabel("Volume")
                .accessibilityValue("\(vm.volume) of \(vm.maxVolume)")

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
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 44, height: 44)
                .background(Color(white: 0.18))
                .clipShape(Circle())
        }
        .accessibilityLabel(step > 0 ? "Volume up" : "Volume down")
        .buttonRepeatBehavior(.enabled)
    }

    // MARK: - Control Buttons

    private var controlButtons: some View {
        HStack(spacing: 12) {
            ControlTile(
                icon: "power",
                label: "Power",
                isActive: vm.isPoweredOn,
                activeColor: .green,
                action: { vm.togglePower() }
            )
            ControlTile(
                icon: vm.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                label: vm.isMuted ? "Unmute" : "Mute",
                isActive: vm.isMuted,
                activeColor: .orange,
                action: { vm.toggleMute() }
            )
            ControlTile(
                icon: "rectangle.on.rectangle.angled",
                label: "Inputs",
                isActive: false,
                activeColor: .blue,
                action: { showInputSelector = true }
            )
        }
    }

    // MARK: - Playback

    private var playbackControls: some View {
        HStack(spacing: 32) {
            playbackButton(icon: "backward.fill", size: 22) {
                vm.playControl(.previous)
            }
            .accessibilityLabel("Previous")
            playbackButton(icon: vm.isPlaying ? "pause.fill" : "play.fill", size: 44) {
                vm.playControl(vm.isPlaying ? .pause : .play)
            }
            .accessibilityLabel(vm.isPlaying ? "Pause" : "Play")
            playbackButton(icon: "forward.fill", size: 22) {
                vm.playControl(.next)
            }
            .accessibilityLabel("Next")
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(Color(white: 0.1))
        .cornerRadius(18)
    }

    private func playbackButton(icon: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size))
                .foregroundColor(size > 30 ? .orange : .white)
        }
    }
}

// MARK: - Control Tile

struct ControlTile: View {
    let icon: String
    let label: String
    let isActive: Bool
    let activeColor: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundColor(isActive ? activeColor : Color(white: 0.6))
                Text(label)
                    .font(.caption2)
                    .foregroundColor(Color(white: 0.4))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 76)
            .background(Color(white: 0.1))
            .cornerRadius(14)
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(isActive ? activeColor.opacity(0.4) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
