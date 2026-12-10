import AVKit
import SwiftUI

/// The phone's current audio output, kept up to date.
@MainActor
final class AudioOutput: ObservableObject {
    @Published private(set) var name = ""
    @Published private(set) var isAirPlay = false
    private var observer: NSObjectProtocol?

    init() {
        update()
        observer = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    private func update() {
        #if DEBUG
        // UI tests and screenshots: `-demoAirPlay YES` pretends the output is the M-One.
        if UserDefaults.standard.bool(forKey: "demoAirPlay") {
            name = "Micromega M-One"
            isAirPlay = true
            return
        }
        #endif
        let output = AppleMusic.output
        name = output.name
        isAirPlay = output.isAirPlay
    }
}

/// Shown on the main screen while the phone's output is still AirPlay but
/// Apple Music is not playing. The M-One speaks the first AirPlay only, so
/// iOS sends all sound there, VoiceOver included, about two seconds late.
/// iOS does not let apps change the output, so the button opens Apple's
/// output menu, where "iPhone" is one tap away.
struct AirPlayOutputBanner: View {
    let deviceName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("Sound goes to \(deviceName) over AirPlay, VoiceOver too.")
            } icon: {
                Image(systemName: "airplayaudio")
            }
            .foregroundColor(.white)
            RouteMenuButton(title: "Back to iPhone", hint: "Opens the output menu. Choose iPhone.")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.1))
        .cornerRadius(18)
        .accessibilityElement(children: .contain)
    }
}

/// A plain button that opens Apple's audio output menu. Apple's AirPlay
/// button, invisible, lies over it and takes the tap (or VoiceOver's double
/// tap): apps cannot open that menu any other way.
struct RouteMenuButton: View {
    let title: LocalizedStringResource
    let hint: LocalizedStringResource

    var body: some View {
        Text(title)
            .font(.headline)
            .foregroundColor(.black)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color.orange)
            .clipShape(Capsule())
            .accessibilityHidden(true)
            .overlay {
                RoutePicker(hidden: true, label: String(localized: title), hint: String(localized: hint))
            }
    }
}

/// Apple's AirPlay button. `hidden`: draws nothing, but still takes taps,
/// and VoiceOver reads `label` and `hint` for it.
struct RoutePicker: UIViewRepresentable {
    var hidden = false
    var label: String?
    var hint: String?

    func makeUIView(context: Context) -> LabeledRoutePickerView {
        let view = LabeledRoutePickerView()
        view.activeTintColor = hidden ? .clear : .systemOrange
        view.tintColor = hidden ? .clear : .white
        view.prioritizesVideoDevices = false
        view.label = label
        view.hint = hint
        return view
    }

    func updateUIView(_ uiView: LabeledRoutePickerView, context: Context) {}
}

/// Gives the picker's own button our label and hint.
final class LabeledRoutePickerView: AVRoutePickerView {
    var label: String?
    var hint: String?

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let label else { return }
        for case let button as UIButton in subviews {
            button.accessibilityLabel = label
            button.accessibilityHint = hint
        }
    }
}
