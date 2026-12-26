import SwiftUI

/// A screen inside the TV sheet, so "Back" can open it again.
enum TVRoute: Hashable {
    case archive(ArchiveStation, day: Date)
}

/// The sound of TV: channels live, and programs of the last 30 days.
struct TVView: View {
    @ObservedObject var vm: DeviceViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var path: [TVRoute]
    @State private var showing: [LiveChannel.ID: String] = [:]
    @State private var opening: LiveChannel.ID?
    @State private var openError: String?
    /// Play the audio description where there is one (also in the archives).
    @AppStorage("tvAudioDescription") private var audioDescription = true

    /// `path` opens the sheet at a channel's archive day.
    init(vm: DeviceViewModel, path: [TVRoute] = []) {
        self.vm = vm
        _path = State(initialValue: path)
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    if let openError {
                        Text(openError).foregroundColor(.orange)
                    }
                    ForEach(LiveChannel.all) { liveRow($0) }
                    Toggle("Audio description", isOn: $audioDescription)
                        .tint(.orange)
                        .accessibilityHint("Plays the version for blind people where a program has one")
                } header: {
                    Text("Live")
                } footer: {
                    Text("Other channels cannot be heard live from Austria: ZDF and ARTE only in Germany, ORF 1 and ORF 2 are copy protected.")
                }
                Section {
                    ForEach(ArchiveStation.tv) { archiveLink($0) }
                } header: {
                    Text("Programs to listen to again")
                } footer: {
                    Text("The sound of the programs of the last 30 days.")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
            .navigationDestination(for: TVRoute.self) { route in
                switch route {
                case .archive(let station, let day):
                    ArchiveView(station: station, day: day, vm: vm, close: { finish(archiveDay: $0) })
                }
            }
            .navigationTitle("TV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.tint(.white)
                }
            }
            .task { await loadShowing() }
        }
    }

    private func liveRow(_ channel: LiveChannel) -> some View {
        Button {
            play(channel)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .foregroundColor(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: channel.name).foregroundColor(.white)
                    if let now = showing[channel.id] {
                        Text("Now: \(now)").font(.caption).foregroundColor(Color(white: 0.65))
                    }
                }
                Spacer(minLength: 0)
                if opening == channel.id {
                    ProgressView().accessibilityHidden(true)
                }
            }
        }
        .disabled(opening != nil)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays the live sound on the amplifier")
    }

    private func archiveLink(_ station: ArchiveStation) -> some View {
        NavigationLink(value: TVRoute.archive(station, day: ORFArchive.availableDays().first!)) {
            Label {
                Text(verbatim: station.name).foregroundColor(.white)
            } icon: {
                Image(systemName: "clock.arrow.circlepath")
                    .symbolRenderingMode(.monochrome)
                    .foregroundColor(.orange)
            }
        }
        .accessibilityHint("Shows the programs of the last 30 days")
    }

    private func loadShowing() async {
        await withTaskGroup(of: (String, String?).self) { group in
            for channel in LiveChannel.all {
                group.addTask { (channel.id, await LiveTV.nowShowing(channel)) }
            }
            for await (id, title) in group {
                if let title { showing[id] = title }
            }
        }
    }

    private func play(_ channel: LiveChannel) {
        opening = channel.id
        openError = nil
        Task {
            defer { opening = nil }
            do {
                let item = try await LiveTV.item(channel, audioDescription: audioDescription)
                vm.play([item])
                finish()
            } catch {
                let message = String(localized: "This channel cannot be played: \(error.localizedDescription)")
                openError = message
                AccessibilityNotification.Announcement(message).post()
            }
        }
    }

    /// Something plays: remember this screen (and the archive's day) for "Back", then close.
    private func finish(archiveDay: Date? = nil) {
        var origin = path
        if let archiveDay, case .archive(let station, _)? = origin.last {
            origin[origin.count - 1] = .archive(station, day: archiveDay)
        }
        vm.playOrigin = .tv(origin)
        dismiss()
    }
}
